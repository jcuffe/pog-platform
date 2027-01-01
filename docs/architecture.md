# Architecture and decisions

## Goals

1. The platform is a Kubernetes cluster on AWS, exposing the full Kubernetes API.
2. AWS operates the control plane, and nodes are created, drained and replaced without us.
3. Every AWS resource needed to bring the cluster up is defined in IaC.
4. Workloads in the cluster are defined and managed with standard, open-source GitOps
   tooling.
5. Within those limits, it is as cheap as possible.

## How it fits together

```
operator --tofu apply--> AWS:  VPC ─ 2 public subnets (one per zone, no NAT)
                               EKS control plane + add-ons (VPC CNI, kube-proxy, CoreDNS, metrics-server)
                               managed node groups: t4g.small, 1 On-Demand + 2 Spot
                               NLB :80/:443 ─► NodePorts 30080/30443 on every node
                               Route53 zone: apex + *.domain → NLB
                               EventBridge schedule: weekly node patching

operator --scripts/bootstrap-flux.sh--> cluster:
  cluster-vars ConfigMap (from OpenTofu outputs) + sops-age Secret (from SSM)
  → kubectl apply clusters/pog/flux-system  (Flux now owns the cluster)

Flux (from git, main branch):
  clusters/pog/flux-system   Flux's own manifests (Flux upgrades itself from git)
  gateway-api-crds           Gateway API definitions         (from kubernetes-sigs/gateway-api)
  └► infra-controllers       Traefik, cert-manager           (Helm, OCI charts)
     └► infra-configs        Gateway, ClusterIssuers         (SOPS-decrypted, vars substituted)
        └► apps              apps/*                          (SOPS-decrypted, vars substituted)
```

### The IaC ↔ GitOps contract

OpenTofu knows things git shouldn't hard-code, such as the domain and the region.
`scripts/bootstrap-flux.sh` writes them into the `flux-system/cluster-vars` ConfigMap, and
Flux substitutes `${DOMAIN}`, `${ACME_EMAIL}`, `${CLUSTER_NAME}`, `${AWS_REGION}` and
`${VPC_CIDR}` into manifests. This ConfigMap and the `sops-age` Secret are the only things
placed in the cluster outside of git. Two port numbers are also shared by hand: Traefik's
NodePorts must match `ingress_ports` in `infra/platform/loadbalancer.tf`.

## Decisions

| Decision | Choice | Why / trade-off |
| --- | --- | --- |
| Kubernetes distribution | Amazon EKS | AWS runs and patches a multi-zone control plane. This replaced an earlier single-node k3s design, which cost less but left the control plane, its data and recovery to us. |
| Region | us-west-1 (N. California), in two zones | Our preference. [Newer accounts get two zones there](https://docs.aws.amazon.com/global-infrastructure/latest/regions/aws-availability-zones.html), the minimum [EKS accepts](https://docs.aws.amazon.com/eks/latest/userguide/network-reqs.html), so losing a whole zone can leave a single node (see [Capacity](#capacity)). A region with three zones would leave two. EKS can't use one of the region's three zones, so [check yours](aws-account.md#3-pre-bootstrap-create-the-state-bucket-and-githubs-access) first. Nothing we configure has to be in us-east-1. |
| Support policy | `STANDARD` | New clusters default to [`EXTENDED`](https://docs.aws.amazon.com/eks/latest/userguide/view-upgrade-policy.html), which adds $0.50/hour once a version leaves standard support. `STANDARD` upgrades the cluster automatically at that point instead. |
| Node management | Managed node group, not EKS Auto Mode | [Managed node groups](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html) already create, drain and replace nodes at no extra charge. Auto Mode adds a per-instance fee and [doesn't support small instances](https://docs.aws.amazon.com/eks/latest/userguide/automode-learn-instances.html). We give up automatic scaling and automatic add-on updates. |
| Nodes | 3 × `t4g.small` (Graviton, 2 vCPU / 2 GiB): 1 On-Demand, and 2 Spot in different zones | See [Capacity](#capacity). AWS's [free trial](https://aws.amazon.com/ec2/faqs/) covers the On-Demand node until 31 December 2027, and AWS can't reclaim it as it can Spot. This also fits the default quotas of 5 vCPUs each. Apps must ship arm64 or multi-arch images. CPU credits are `standard`, because T4g [defaults to unlimited](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/burstable-performance-instances-unlimited-mode-concepts.html), which can bill extra. |
| Node patching | Weekly EventBridge schedule calling [`UpdateNodegroupVersion`](https://docs.aws.amazon.com/eks/latest/APIReference/API_UpdateNodegroupVersion.html) | EKS replaces nodes with the newest image but only when asked. The schedule's role can do nothing else. |
| Network | Public subnets, no NAT gateway | A NAT gateway costs $0.048/hour (about $35/month) plus traffic. Nodes have public IPs, but their security group admits only the load balancer and the cluster. |
| Load balancer | Network Load Balancer owned by OpenTofu, targeting Traefik NodePorts | No load balancer controller to run and upgrade, no AWS permissions inside the cluster, and DNS stays in one place. |
| Client addresses | Proxy protocol, with client IP preservation off | With preservation on, a node [can't reach itself through the load balancer](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/load-balancer-troubleshooting.html), which breaks cert-manager's self-check. Traefik trusts the protocol only from the VPC. |
| Infrastructure changes | GitHub Actions with short-lived AWS credentials, approved per run | No stored AWS keys and nothing to install. The role is an administrator, so the `production` environment's approval protects the account. See [deployments](deployments.md). |
| Cluster access | Public API endpoint, protected by AWS sign-in and not by IP address | Every request [must be authenticated by IAM](https://docs.aws.amazon.com/help-panel/eks/latest/console/hp-cluster-configure-endpoint-access.html), and anonymous callers [reach only health checks](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions-extended.html). Only GitHub Actions and `cluster_admin_users` have access. Our addresses rotate, so an allowlist would lock us out or admit a whole provider. The cost is that a flaw exploitable before sign-in would be exposed until AWS patches it. A [private endpoint](https://docs.aws.amazon.com/eks/latest/userguide/cluster-endpoint.html#private-access) avoids that, but needs a VPN or a bastion to run. |
| Node IAM vs pods | IMDSv2 with hop limit 1 | Ordinary pods can't use the node role. (A `hostNetwork: true` pod could, so don't give apps host networking.) Use EKS Pod Identity if an app needs AWS access. |
| Network policies | Enforced by the [VPC CNI](https://docs.aws.amazon.com/eks/latest/userguide/cni-network-policy-configure.html) | Off by default on EKS, where policies are then accepted but ignored. |
| Traffic routing | [Gateway API](https://github.com/kubernetes-sigs/gateway-api) (standard channel), implemented by Traefik | The successor to Ingress, and portable: another implementation can replace Traefik without rewriting apps. Each app has its own HTTPS listener that only its namespace can use, so apps can't take each other's hostnames. The cost is one listener to add per app. [rust-web-server (rws)](https://github.com/bohdaq/rust-web-server) was considered: it is faster in its own benchmark, but its Gateway API support dates from October 2026, and it has one main author and no independent audit. |
| TLS | cert-manager, Let's Encrypt **HTTP-01** via Traefik | Needs no cloud credentials inside the cluster. A wildcard DNS record makes every `<app>.<domain>` resolve with no per-app DNS work. |
| IaC tool | OpenTofu | Open source (MPL-2.0), HCL, native S3 state locking (no DynamoDB). |
| GitOps tool | Flux v2 (source, kustomize, helm and notification controllers only) | CNCF graduated, and decrypts SOPS natively. The image-automation controllers are left out to save memory and pod slots. |
| Chart sources | OCI registries (`OCIRepository` + `chartRef`) | Avoids source-controller caching large Helm `index.yaml` files on small nodes. Versions are pinned exactly. |
| Secrets | SOPS + age; private key in SSM Parameter Store | Encrypted secrets live in git next to the app that uses them. OpenTofu state never contains the key. CI rejects plaintext `Secret`s. |
| State | S3 (versioned, SSE, TLS-only, no public access), `use_lockfile` locking | It costs pennies and holds no secrets by design. |

## Capacity

EKS limits pods per node by network interfaces:
[`interfaces × (IPs per interface − 1) + 2`](https://awslabs.github.io/amazon-eks-ami/nodeadm/doc/examples/#defining-a-max-pods-expression).
A `t4g.small` has [3 interfaces with 4 IPs each](https://docs.aws.amazon.com/ec2/latest/instancetypes/gp.html),
so 11 pods. Each node reserves
[`255 MiB + 11 MiB × max pods`](https://github.com/awslabs/amazon-eks-ami/blob/e7b9ad1/nodeadm/internal/kubelet/config.go#L466)
and evicts pods below 100 MiB free.

| | Per node | Three nodes | One node lost |
| --- | --- | --- | --- |
| Pod slots, after the two per-node pods (VPC CNI, kube-proxy) | 9 | 27 | 18 |
| Memory for pods (nominal) | ~1.5 GiB | ~4.6 GiB | ~3.1 GiB |

The platform needs about 12 to 13 of those slots: Flux 4, cert-manager 3, Traefik 2,
CoreDNS 2 and metrics-server 1 to 2. **Pod slots run out before memory does.** To keep
surviving the loss of a node, keep the total at 18 or fewer.

**Losing a whole zone can leave one node**, with 9 slots. That is too few for everything, so
some pods, possibly including your apps, would wait until a replacement Spot node starts in
the surviving zone. The On-Demand node stays in one zone, so it returns only when that zone does.

Don't raise the limit to EKS's 110-pod maximum on these nodes: that would reserve 1,465 MiB
of each node's 2 GiB. Add nodes or use a larger `instance_types` value.

## Costs

us-west-1, 730 hours, checked 31 December 2026 against AWS's
[EKS](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonEKS/current/us-west-1/index.json),
[load balancer](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSELB/current/us-west-1/index.json),
[VPC](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/us-west-1/index.json),
[Route53](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonRoute53/current/index.json) and
EC2 price lists and its [Spot price page](https://aws.amazon.com/ec2/spot/pricing/). (AWS hosts
the price files for every region in us-east-1, hence the links.)

| Item | Rate | Monthly |
| --- | --- | --- |
| EKS control plane | $0.10/hour | $73.00 |
| 1 × `t4g.small` On-Demand, in the free trial (then $0.02/hour, $14.60) | $0 | $0.00 |
| 2 × `t4g.small` Spot | $0.007/hour | $10.22 |
| 5 public IPv4 addresses (3 nodes, 2 load balancer) | $0.005/hour | $18.25 |
| Network Load Balancer, before usage ($0.006 per capacity unit-hour) | $0.0252/hour | $18.40 |
| 3 × 20 GiB gp3 | $0.096/GiB | $5.76 |
| Route53 hosted zone | $0.50 | $0.50 |
| **Total** | | **about $126** (about $141 once the trial ends) |

Set `budget_alert_email` to get an email at 80% of actual spend and at 100% of forecast
spend.

## Known limitations

- **Single-replica apps still have short gaps.** When a node goes, they restart on another
  one. Run two replicas with a topology spread, as `apps/hello` does.
- **Large pods don't fit.** Nothing over roughly 1.4 GiB can be scheduled.
- **No persistent storage yet.** EKS has no storage driver until its EBS CSI add-on is
  installed. See [Adding persistent storage](operations.md#adding-persistent-storage).
- **No autoscaling.** Capacity is set by `on_demand_node_count` and `spot_node_count`.
- **No observability stack yet.** metrics-server is included (`kubectl top`); logs and
  metrics backends are future work.
