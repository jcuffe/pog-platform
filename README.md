# pog-platform

A low-cost Kubernetes platform on AWS for running our web applications.

- **Cluster:** a single-node [k3s](https://k3s.io) cluster (full Kubernetes API) on an
  ARM (Graviton) Spot instance. Its state lives on a persistent EBS volume, so the node
  itself is disposable.
- **Infrastructure as code:** [OpenTofu](https://opentofu.org) creates every AWS resource,
  from the state bucket to DNS, including the script that boots the node.
- **GitOps:** [Flux](https://fluxcd.io) reconciles everything inside the cluster from this
  repository: ingress ([Traefik](https://traefik.io)), TLS
  ([cert-manager](https://cert-manager.io) + Let's Encrypt), and the apps. Secrets are
  committed encrypted with [SOPS](https://getsops.io) + age.

Expected cost is about **$15–18/month** (see [costs](docs/architecture.md#costs)). The
manifests under `clusters/`, `infrastructure/` and `apps/` are plain Kubernetes + Flux, so
they can move to EKS later ([migration notes](docs/architecture.md#migrating-to-eks)).

```mermaid
flowchart LR
    user([Users]) -- "HTTPS *.domain" --> eip[Elastic IP]
    subgraph aws[AWS account]
        r53[Route53 zone<br/>apex + wildcard A] -.-> eip
        subgraph vpc[VPC: one public subnet, no NAT]
            eip --> node
            subgraph asg[Auto-scaling group: exactly 1 Spot instance]
                node[k3s node<br/>Traefik, cert-manager, Flux, apps]
            end
        end
        ebs[(EBS data volume<br/>k3s state + PVs)] --- node
        dlm[DLM daily snapshots] -.-> ebs
        ssm[SSM Parameter Store<br/>kubeconfig, SOPS age key]
    end
    node -- "pulls desired state" --> gh[(GitHub: this repo)]
    op([Operator]) -- "SSM tunnel :6443<br/>(no open ports)" --> node
    op -- "tofu apply" --> aws
    op -- "git push" --> gh
```

## Repository layout

| Path | What | Managed by |
| --- | --- | --- |
| `infra/bootstrap/` | S3 bucket for OpenTofu state (applied once, local state) | `tofu` |
| `infra/platform/` | VPC, security group, IAM, Elastic IP, EBS volume + snapshots, auto-scaling group, Route53, budget, node boot script | `tofu` |
| `clusters/pog/` | Flux entry point for this cluster: Flux itself plus the reconciliation order | Flux |
| `infrastructure/controllers/` | Traefik and cert-manager Helm releases | Flux |
| `infrastructure/configs/` | Let's Encrypt `ClusterIssuer`s | Flux |
| `apps/` | Applications, one directory each (`hello` is the example) | Flux |
| `scripts/` | Operator helpers: tunnel, kubeconfig, shell, SOPS key setup, validation | you |
| `docs/` | [Architecture & decisions](docs/architecture.md), [operations runbook](docs/operations.md) | |

## Prerequisites

- An AWS account and AWS CLI v2 credentials with admin-level access, plus the
  [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html)
- A domain (or subdomain) whose NS records you can change
- CLI tools: `tofu` (1.10 or later), `age`, `sops`, `kubectl`, `flux`

## Bootstrap (first time)

**0. Merge this repository into `master`.** The node clones `master` at boot, and Flux
tracks it.

**1. Create the state bucket.**

```bash
tofu -chdir=infra/bootstrap init
```

```bash
tofu -chdir=infra/bootstrap apply
```

```bash
tofu -chdir=infra/bootstrap output -raw backend_config > infra/platform/backend.hcl
```

**2. Create the SOPS key.** This stores the age private key in SSM and writes its public
key into `.sops.yaml`. Back up the private key as the script suggests.

```bash
scripts/sops-init.sh
```

**3. Configure.** Copy the example and set at least `domain` and `acme_email`:

```bash
cp infra/platform/terraform.tfvars.example infra/platform/terraform.tfvars
```

Then commit `.sops.yaml`, `infra/platform/terraform.tfvars` and `infra/platform/backend.hcl`.
None of them is secret. `backend.hcl` contains your AWS account ID in the bucket name; AWS
does not treat that as secret, but add it to `.gitignore` if you'd rather not publish it.

**4. Create the DNS zone first and delegate it**, so that Let's Encrypt can reach the node
as soon as it starts. Otherwise cert-manager backs off failed attempts for hours.

```bash
tofu -chdir=infra/platform init -backend-config=backend.hcl
```

```bash
tofu -chdir=infra/platform apply -target=aws_route53_zone.this
```

```bash
tofu -chdir=infra/platform output name_servers
```

Set those name servers as your domain's NS records at the registrar (or as an NS record
in the parent zone, for a subdomain). Check delegation with `dig NS <domain>`.

**5. Create everything else.**

```bash
tofu -chdir=infra/platform apply
```

The node boots, attaches its data volume, installs k3s and starts Flux. Flux then
installs Traefik, cert-manager, the issuers and the apps. This takes about 5–10 minutes.

**6. Connect.** Keep the tunnel running in one terminal:

```bash
scripts/tunnel.sh
```

And in another:

```bash
scripts/kubeconfig.sh && export KUBECONFIG=~/.kube/pog.yaml
```

```bash
flux get kustomizations
```

**7. Smoke test.** This should return request details over a valid certificate:

```bash
curl https://hello.<your-domain>
```

From here on, the day-to-day loop is to edit manifests, commit, and push. Flux applies
the change within about a minute. See [docs/operations.md](docs/operations.md) for
deploying apps, managing secrets, upgrades, backups and troubleshooting.

## Validation

`scripts/validate.sh` runs offline and CI runs it on every push and pull request
(`.github/workflows/validate.yaml`). It checks:

- OpenTofu formatting and validation
- OpenTofu tests against a mocked AWS provider. These pin the security properties: no
  SSH or API ports, IMDSv2 with hop limit 1, encrypted volumes, Spot by default.
- shellcheck on the rendered node boot script and all operator scripts
- `kustomize build` plus kubeconform schema checks of every manifest
- a guard that fails if a plaintext `Secret` is ever committed
