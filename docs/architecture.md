# Architecture and decisions

## Goals

1. The platform is a Kubernetes cluster on AWS, exposing the full Kubernetes API.
2. Every AWS resource needed to bring the cluster up is defined in IaC.
3. Workloads in the cluster are defined and managed with standard, open-source GitOps
   tooling.
4. It is as cheap as possible for now, and portable to EKS later.

## How it fits together

```
operator --tofu apply--> AWS:  VPC ─ public subnet ─ security group (80/443 only)
                               Elastic IP ◄─────────────────────┐ (claimed at boot)
                               EBS data volume (gp3, encrypted) ◄┤ (attached at boot)
                               ASG (min=max=1, Spot) ─► EC2 node ┘
                               Route53 zone: apex + *.domain → Elastic IP
                               SSM params: sops age key (in), kubeconfig (out)
                               DLM: daily data-volume snapshots, keeps 7

EC2 node boot (infra/platform/templates/user-data.sh.tftpl):
  claim EIP → attach/mount data volume at /var/lib/rancher → install k3s
  → publish kubeconfig to SSM → create cluster-vars ConfigMap + sops-age Secret
  → kubectl apply clusters/pog/flux-system  (Flux now owns the cluster)

Flux (from git, master branch):
  clusters/pog/flux-system   Flux's own manifests (Flux upgrades itself from git)
  infra-controllers          Traefik, cert-manager           (Helm, OCI charts)
  └► infra-configs           Let's Encrypt ClusterIssuers    (SOPS-decrypted, vars substituted)
     └► apps                 apps/*                           (SOPS-decrypted, vars substituted)
```

### The IaC ↔ GitOps contract

OpenTofu knows things git shouldn't hard-code, such as the domain, the public IP and the
region. The boot script writes them into the `flux-system/cluster-vars` ConfigMap, and
Flux substitutes `${DOMAIN}`, `${ACME_EMAIL}`, `${PUBLIC_IP}`, `${CLUSTER_NAME}` and
`${AWS_REGION}` into manifests. This ConfigMap and the `sops-age` Secret are the only
things placed in the cluster outside of git. Any future cluster, such as one on EKS,
needs only those two objects to run the same tree.

## Decisions

| Decision | Choice | Why / trade-off |
| --- | --- | --- |
| Kubernetes distribution | k3s, single server node, embedded SQLite datastore | A certified, complete Kubernetes API with about 500–700 MiB of control-plane overhead. With SQLite (rather than embedded etcd), a replacement node with a new private IP simply resumes the cluster. |
| IaC tool | OpenTofu | Open source (MPL-2.0), HCL, native S3 state locking (no DynamoDB). It stays nearly interchangeable with Terraform. |
| GitOps tool | Flux v2 (source, kustomize, helm and notification controllers only) | CNCF graduated, about 200–300 MiB in total, and decrypts SOPS natively. The image-automation controllers are left out to save memory. |
| Instance | `t4g.medium` (Graviton, 2 vCPU / 4 GiB), Spot | Cheapest $/GiB. Apps must ship arm64 or multi-arch images. CPU credits are set to `standard`, so there are never surprise "unlimited" charges. |
| Node lifecycle | ASG of exactly 1, plus a persistent EBS volume and Elastic IP claimed at boot | The node is cattle and the volume is the pet. Spot interruptions, AMI or k3s upgrades and user-data changes all replace the node and keep the cluster. The `RequiresMountsFor` systemd guard stops k3s from ever starting on an empty disk. |
| Network | Dedicated VPC, one public subnet, no NAT gateway, no VPC endpoints | A NAT gateway (~$32/mo) or interface endpoints (~$7/mo each) would cost more than the node. |
| Operator access | SSM Session Manager: port-forward 6443 and shell | No SSH keys and no internet-facing API server. Access is authenticated and audited by AWS IAM. The security group allows only 80/443. |
| Node IAM vs pods | IMDSv2 with hop limit 1 | Only host processes (the boot script) can use the node role. Pods can't reach instance metadata, so a compromised app can't read the SOPS key or attach volumes. (A `hostNetwork: true` pod could, so don't give apps host networking.) |
| TLS | cert-manager, Let's Encrypt **HTTP-01** via Traefik | Needs no cloud credentials inside the cluster. DNS-01 (needed only for wildcard certificates) would mean exposing Route53 write access to pods, because k3s has no built-in IRSA or Pod Identity. A wildcard DNS record makes every `<app>.<domain>` resolve with no per-app DNS work. |
| Ingress | Traefik (Helm, managed by Flux; k3s's bundled copy disabled) | Actively maintained, supports Ingress, its own CRDs and Gateway API. k3s ServiceLB binds 80/443 on the node, so no AWS load balancer is needed (an NLB is ~$16+/mo). |
| Chart sources | OCI registries (`OCIRepository` + `chartRef`) | Avoids source-controller caching multi-megabyte Helm `index.yaml` files on a memory-constrained node. Versions are pinned exactly. |
| Secrets | SOPS + age; private key in SSM Parameter Store (free tier) | Encrypted secrets live in git next to the app that uses them. A replacement node fetches the key at boot, and OpenTofu state never contains it. CI rejects plaintext `Secret`s. |
| State | S3 (versioned, SSE, TLS-only, no public access), `use_lockfile` locking | It costs pennies. The state holds no secrets by design: the SOPS key and kubeconfig parameters are written outside OpenTofu. |
| Storage | k3s `local-path` StorageClass on the data volume | Free, and survives node replacement because it is on the data volume. Backed up by the daily snapshots. |
| Persistence safety | `prevent_destroy` on the data volume and state bucket | An accidental `tofu destroy` or a forced replacement can't take the cluster's data with it. |

## Costs

Approximate us-east-1 prices. Check the current
[EC2 Spot](https://aws.amazon.com/ec2/spot/pricing/) and
[EBS](https://aws.amazon.com/ebs/pricing/) pricing pages for your region.

| Item | Monthly |
| --- | --- |
| `t4g.medium` Spot (about $0.010–0.014/h; On-Demand is $0.0336/h ≈ $24.50) | ~$7–10 |
| Public IPv4 address (Elastic IP, $0.005/h) | $3.65 |
| EBS gp3: 10 GiB root + 20 GiB data at $0.08/GiB | $2.40 |
| Daily snapshots, 7 kept (incremental) | ~$0.50–1 |
| Route53 hosted zone | $0.50 |
| S3 state, SSM Parameter Store (standard), Session Manager, DLM, two Budgets | ~$0 |
| Data transfer out (first 100 GB/month free) | ~$0 |
| **Total** | **~$15–18** (On-Demand: ~$31–33) |

Set `budget_alert_email` to get an email at 80% of actual spend and at 100% of forecast
spend.

## Known limitations

- **Single point of failure.** Replacing the node (after a Spot interruption, an upgrade or
  any user-data change) means roughly 3–6 minutes of downtime while the new instance
  boots, re-attaches the volume and restarts pods.
- **Spot interruptions** are rare for `t4g.medium` but do happen. If one pool lacks
  capacity, the node can't launch until it returns: add similar types to
  `instance_types`, or set `use_spot = false`.
- **Single AZ.** The EBS volume is bound to one availability zone, so an AZ outage takes
  the platform down until it is restored (or until you restore a snapshot into another
  AZ).
- **Snapshots are crash-consistent**, not application-consistent. Databases that need
  point-in-time guarantees should also do their own logical backups.
- **No observability stack yet.** Metrics-server is included (`kubectl top`); logs and
  metrics backends are future work.

## Migrating to EKS

What carries over unchanged: everything under `apps/`, the Flux tree layout, SOPS-encrypted
secrets, cert-manager and the issuers.

What changes:

1. **IaC:** a new stack (an EKS cluster, managed node groups, the AWS Load Balancer
   Controller and the EBS CSI driver via IRSA or Pod Identity) that creates the
   `cluster-vars` ConfigMap and `sops-age` Secret and bootstraps Flux. Flux's own
   `flux bootstrap` or the Terraform/OpenTofu Flux provider both work here.
2. **Traefik:** its Service becomes an NLB (service annotations in the HelmRelease values).
   DNS then points at the NLB instead of the Elastic IP.
3. **Storage:** apps that request the default StorageClass get EBS gp3 instead of
   local-path. Move data by restoring backups, not by moving volumes.
4. **Cluster directory:** add `clusters/<new-cluster>/` pointing at the same
   `infrastructure/` and `apps/` paths, run both clusters side by side, cut DNS over,
   then retire this one.
