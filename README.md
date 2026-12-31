# pog-platform

A Kubernetes platform on AWS for running our web applications.

- **Cluster:** [Amazon EKS](https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html).
  AWS runs the control plane. Workloads run on three small ARM (Graviton) instances
  across two availability zones in us-west-1: one On-Demand and two Spot, in managed node
  groups.
- **Infrastructure as code:** [OpenTofu](https://opentofu.org) creates the AWS resources, from
  the network to the load balancer and DNS. A small CloudFormation template creates the few
  things OpenTofu itself needs.
- **GitOps:** [Flux](https://fluxcd.io) reconciles everything inside the cluster from this
  repository: the [Gateway API](https://gateway-api.sigs.k8s.io)
  ([Traefik](https://traefik.io)), TLS
  ([cert-manager](https://cert-manager.io) + Let's Encrypt), and the apps. Secrets are
  committed encrypted with [SOPS](https://getsops.io) + age.

Expected cost is about **$126/month** (see [costs](docs/architecture.md#costs)).

```mermaid
flowchart LR
    user([Users]) -- "HTTPS *.domain" --> nlb
    subgraph aws[AWS account]
        r53[Route53 zone<br/>apex + wildcard] -.-> nlb
        cp[EKS control plane<br/>run by AWS]
        subgraph vpc[VPC in us-west-1: two public subnets, no NAT]
            nlb[Network Load Balancer] --> n1 & n2 & n3
            subgraph ng[Managed node groups: t4g.small]
                n1[zone 1<br/>On-Demand]
                n2[zone 1<br/>Spot]
                n3[zone 2<br/>Spot]
            end
        end
        cp --- ng
        sched[EventBridge schedule<br/>weekly node patching] -.-> ng
        ssm[SSM Parameter Store<br/>SOPS age key]
    end
    ng -- "Flux pulls desired state" --> gh[(GitHub: this repo)]
    op([Operator]) -- "kubectl: IAM login,<br/>allowed IPs only" --> cp
    op -- "git push,<br/>approve runs" --> gh
    gh -- "GitHub Actions:<br/>tofu apply" --> aws
```

## Repository layout

| Path | What | Managed by |
| --- | --- | --- |
| `infra/bootstrap/` | CloudFormation template for what OpenTofu needs first: its state bucket, and the role GitHub Actions uses | you, in the AWS console |
| `infra/platform/` | VPC, EKS cluster and add-ons, node group, load balancer, IAM, Route53, node patching, budget | GitHub Actions |
| `clusters/pog/` | Flux entry point for this cluster: Flux itself plus the reconciliation order | Flux |
| `infrastructure/controllers/` | Traefik and cert-manager Helm releases | Flux |
| `infrastructure/configs/` | The public `Gateway` (one listener per app) and Let's Encrypt `ClusterIssuer`s | Flux |
| `apps/` | Applications, one directory each (`hello` is the example) | Flux |
| `scripts/` | Operator helpers: Flux bootstrap, kubeconfig, SOPS key setup, validation | you |
| `docs/` | [AWS account setup](docs/aws-account.md), [deploying infrastructure](docs/deployments.md), [architecture & decisions](docs/architecture.md), [operations runbook](docs/operations.md) | |

## Prerequisites

- An AWS account: [setting up the AWS account](docs/aws-account.md) covers it, and what is
  free.
- An EC2 Spot quota increase to 20 vCPUs: [request it](docs/aws-account.md#4-check-credits-and-quotas) early, but don't wait for it. The two Spot nodes
  use 4 of the [default 5 vCPUs](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/using-spot-limits.html),
  and the On-Demand node uses 2 of a separate quota. The increase gives EKS room to
  [start a replacement](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-groups.html)
  before AWS reclaims a Spot node.
- A domain (or subdomain) whose NS records you can change
- For steps 2 and 6 only: the AWS CLI signed in as an administrator, `age`, `sops`,
  `kubectl`, `flux` and `jq`

## Bootstrap (first time)

**0. Merge this repository into `main`.** Flux tracks that branch.

**1. Pre-bootstrap.** Create your `pog.admin` user, protect the `production` environment in
GitHub, and deploy one CloudFormation template:
[setting up the AWS account](docs/aws-account.md#2-create-your-user).

**2. Create the SOPS key.** This stores the age private key in SSM and writes its public
key into `.sops.yaml`. Back up the private key as the script suggests.

```bash
scripts/sops-init.sh
```

**3. Configure.** Fill in a copy of `infra/platform/terraform.tfvars.example` and upload it
to the state bucket as `config/platform.tfvars`. Set `domain`, `acme_email` and
`api_allowed_cidrs`. If the account has used Spot before, search the IAM console's **Roles**
page for `AWSServiceRoleForEC2Spot`. If it exists, set
`create_spot_service_linked_role = false`.

Commit and push `.sops.yaml`.

**4. Create the platform.** Run the **infrastructure** workflow for `platform`, and approve
its plan and apply jobs. Then add the `availability_zones` output to `platform.tfvars` to
pin the zones.

**5. Delegate the domain**, so that Let's Encrypt can reach the platform. Set the
`name_servers` output as your domain's NS records at the registrar (or as an NS record in
the parent zone, for a subdomain). Check with `dig NS <domain>`.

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
  limit 1, no paid extended support, one On-Demand and two Spot nodes, at least two
  zones.
- cfn-lint on the CloudFormation template
- shellcheck on all operator scripts
- `kustomize build` plus kubeconform schema checks of every manifest
- a guard that fails if a plaintext `Secret` is ever committed
