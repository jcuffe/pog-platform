# pog-platform

A Kubernetes platform on AWS for running our web applications.

- **Cluster:** [Amazon EKS](https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html).
  AWS runs the control plane. Workloads run on three small ARM (Graviton) instances in
  three availability zones: one On-Demand and two Spot, in managed node groups.
- **Infrastructure as code:** [OpenTofu](https://opentofu.org) creates every AWS resource,
  from the state bucket to the load balancer and DNS.
- **GitOps:** [Flux](https://fluxcd.io) reconciles everything inside the cluster from this
  repository: the [Gateway API](https://gateway-api.sigs.k8s.io)
  ([Traefik](https://traefik.io)), TLS
  ([cert-manager](https://cert-manager.io) + Let's Encrypt), and the apps. Secrets are
  committed encrypted with [SOPS](https://getsops.io) + age.

Expected cost is about **$127/month** (see [costs](docs/architecture.md#costs)).

```mermaid
flowchart LR
    user([Users]) -- "HTTPS *.domain" --> nlb
    subgraph aws[AWS account]
        r53[Route53 zone<br/>apex + wildcard] -.-> nlb
        cp[EKS control plane<br/>run by AWS]
        subgraph vpc[VPC: three public subnets, no NAT]
            nlb[Network Load Balancer] --> n1 & n2 & n3
            subgraph ng[Managed node groups: t4g.small]
                n1[zone 1<br/>On-Demand]
                n2[zone 2<br/>Spot]
                n3[zone 3<br/>Spot]
            end
        end
        cp --- ng
        sched[EventBridge schedule<br/>weekly node patching] -.-> ng
        ssm[SSM Parameter Store<br/>SOPS age key]
    end
    ng -- "Flux pulls desired state" --> gh[(GitHub: this repo)]
    op([Operator]) -- "kubectl: IAM login,<br/>allowed IPs only" --> cp
    op -- "tofu apply" --> aws
    op -- "git push" --> gh
```

## Repository layout

| Path | What | Managed by |
| --- | --- | --- |
| `infra/bootstrap/` | S3 bucket for OpenTofu state (applied once, local state) | `tofu` |
| `infra/platform/` | VPC, EKS cluster and add-ons, node group, load balancer, IAM, Route53, node patching, budget | `tofu` |
| `clusters/pog/` | Flux entry point for this cluster: Flux itself plus the reconciliation order | Flux |
| `infrastructure/controllers/` | Traefik and cert-manager Helm releases | Flux |
| `infrastructure/configs/` | The public `Gateway` (one listener per app) and Let's Encrypt `ClusterIssuer`s | Flux |
| `apps/` | Applications, one directory each (`hello` is the example) | Flux |
| `scripts/` | Operator helpers: Flux bootstrap, kubeconfig, SOPS key setup, validation | you |
| `docs/` | [AWS account setup](docs/aws-account.md), [architecture & decisions](docs/architecture.md), [operations runbook](docs/operations.md) | |

## Prerequisites

- An AWS account and AWS CLI access as an administrator:
  [setting up the AWS account](docs/aws-account.md) covers both, and what is free.
- An EC2 Spot quota increase: request it early, but don't wait for it. The two Spot nodes
  use 4 of the [default 5 vCPUs](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/using-spot-limits.html),
  and the On-Demand node uses 2 of a separate quota. The increase gives EKS room to
  [start a replacement](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html)
  before AWS reclaims a Spot node:

  ```bash
  aws service-quotas request-service-quota-increase --service-code ec2 --quota-code L-34B43A08 --desired-value 20
  ```

- A domain (or subdomain) whose NS records you can change
- CLI tools: `tofu` (1.10 or later), `age`, `sops`, `kubectl`, `flux`, `jq`

## Bootstrap (first time)

**0. Merge this repository into `main`.** Flux tracks that branch.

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

**3. Configure.** Copy the example and set `domain`, `acme_email` and `api_allowed_cidrs`:

```bash
cp infra/platform/terraform.tfvars.example infra/platform/terraform.tfvars
```

If the account has used Spot before, check for its service role. If this command finds it,
set `create_spot_service_linked_role = false`:

```bash
aws iam get-role --role-name AWSServiceRoleForEC2Spot
```

Commit and push `.sops.yaml`. `terraform.tfvars` and `backend.hcl` hold no credentials, but
this repository is public and they reveal your IP address and AWS account ID. Commit them
only if you're comfortable with that.

**4. Create the DNS zone first and delegate it**, so that Let's Encrypt can reach the
platform as soon as it starts.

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

Then copy the `availability_zones` output into `terraform.tfvars` to pin the zones.

**6. Hand the cluster to Flux.** This writes a kubeconfig, creates the two objects Flux
needs, and installs Flux. Flux then installs Traefik, cert-manager, the issuers and the
apps.

```bash
scripts/bootstrap-flux.sh
```

```bash
export KUBECONFIG=~/.kube/pog.yaml
```

```bash
flux get kustomizations --watch
```

**7. Smoke test.** This should return request details over a valid certificate:

```bash
curl https://hello.<your-domain>
```

From here on, the day-to-day loop is to edit manifests, commit, and push. Flux applies
the change within about a minute. See [docs/operations.md](docs/operations.md) for
deploying apps, managing secrets, upgrades and troubleshooting.

## Validation

`scripts/validate.sh` runs without AWS credentials, and CI runs it on every pull request and
every push to `main` (`.github/workflows/validate.yaml`). It checks:

- OpenTofu formatting and validation
- OpenTofu tests against a mocked AWS provider. These pin the security, cost and
  availability properties: nodes reachable only from the load balancer, IMDSv2 with hop
  limit 1, no paid extended support, one On-Demand and two Spot nodes, three zones.
- shellcheck on all operator scripts
- `kustomize build` plus kubeconform schema checks of every manifest
- a guard that fails if a plaintext `Secret` is ever committed
