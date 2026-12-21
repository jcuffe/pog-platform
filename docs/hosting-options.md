# Hosting options for a single-node cluster (budget first)

Status: **research, December 2026.** No decision has been made yet. Nothing in `infra/` has changed.

## Question

The platform was designed as a Kubernetes platform on AWS. Cost is now the main concern.
Which major cloud provider is the cheapest place to run our single-node k3s cluster on one
VM, and what would it cost us to move?

## What the node has to hold

The cluster already runs k3s, Flux, Traefik and cert-manager. Using the figures in
[architecture.md](architecture.md), that baseline needs about **1.2–1.5 GiB of RAM before
any apps run**:

| Component | Approx. RAM |
| --- | --- |
| OS + k3s control plane (SQLite) | 700–900 MiB |
| Flux (4 controllers) | 200–300 MiB |
| Traefik + cert-manager (3 pods) | 200–300 MiB |

So the practical floor is **2 GiB** (tight), and **4 GiB** is comfortable. Free-tier VMs
with 1 GiB (GCP e2-micro, Azure B1s/B2pts v2/B2ats v2) cannot run this stack, so they are
excluded below.

The VM also needs a public IPv4 address (Let's Encrypt HTTP-01 and users reach it
directly), about 30 GiB of disk, and outbound internet access.

## Options compared

Monthly figures assume 730 hours in a US region. Compute prices come from third-party price
trackers and press coverage, because the vendors' own pricing pages could not be fetched
from the research environment. Spot prices move, so treat every figure as ±20% and check
the provider's calculator before deciding.

| Option | vCPU / RAM | Compute | IPv4 | Disk | **Total / mo** | Notes |
| --- | --- | --- | --- | --- | --- | --- |
| **Oracle (OCI) Always Free, Ampere A1** (arm64) | 2 OCPU / 12 GB | $0 | $0 | $0 (200 GB free) | **~$0–1** | Free allowance halved in June 2026. Capacity and reclamation risks (see below). |
| AWS `t4g.medium` Spot (**today's design**) | 2 / 4 GiB | ~$12 (≈$0.0164/h) | $3.65 | ~$3 | **~$19–20** | Already built and tested. Spot prices have risen since our earlier $15–18 estimate. |
| AWS `t4g.small` Spot (downsize) | 2 / 2 GiB | ~$6 (est.) | $3.65 | ~$3 | **~$13** | Tight on RAM. A one-variable change in the existing code. |
| AWS Lightsail 2 GB bundle (x86) | 2 / 2 GiB | $12 bundle | included | 60 GB included | **~$12.50** | Flat price, 3 TB transfer included. No Spot or ASG, so our self-healing design doesn't carry over. |
| GCP `t2a-standard-2` Spot (arm64) | 2 / 8 GB | ~$15.50 (≈$0.0213/h) | ~$3.65 | ~$0–3 | **~$19–22** | Lots of RAM per dollar. 30-second preemption notice. T2A is only in a few regions. |
| GCP `e2-medium` Spot (x86) | 2 / 4 GiB | ~$17–23 | ~$3.65 | ~$0–3 | **~$21–30** | Trackers disagree on the price. No better than AWS. |
| AWS `t4g.medium` On-Demand | 2 / 4 GiB | $24.50 | $3.65 | ~$3 | **~$31–33** | Reference point. |
| Azure `B2pls v2` (arm64) | 2 / 4 GiB | $24.50 (Spot ≈$22) | $3.65 | ~$2.40 | **~$28–31** | The only Azure size with enough RAM. The 12-month free VMs have just 1 GiB. |

All options also need DNS. Keeping the Route53 zone costs $0.50/month wherever the node
runs, or a free DNS provider can be used.

**Not an option:** AWS's free `t4g.small` trial ends **31 December 2026**, so we can't
build on it.

## Oracle Cloud Always Free: the details that matter

OCI is the only major provider whose free tier is large enough for this stack, and it gives
3× the RAM of our current node. The catches:

1. **The allowance can change without notice.** In June 2026 Oracle cut the Always Free A1
   allowance from 4 OCPU / 24 GB to **2 OCPU / 12 GB** (1,500 OCPU-hours and 9,000
   GB-hours a month). The change was made by editing the documentation, with no
   announcement, and free-only tenancies over the new limit had their instances shut down.
   Whether Pay As You Go (PAYG) tenancies keep the old limit is disputed, so plan on
   2 / 12.
2. **Idle reclamation.** Oracle may reclaim an Always Free instance if, over 7 days, its
   95th-percentile CPU, network *and* (for A1) memory use are all under 20%. A quiet
   platform would plausibly meet that test. Our baseline uses about 1.5 GB, which is under
   20% of 12 GB. Reports say upgrading the tenancy to PAYG (which still bills $0 for
   Always Free resources) exempts it from reclamation. **Confirm this with Oracle before
   relying on it.**
3. **Capacity.** In popular regions, A1 launches often fail with "out of host capacity",
   sometimes for days. PAYG tenancies reportedly get capacity much more easily.
4. **The home region is permanent.** Always Free resources exist only in the region chosen
   at sign-up.
5. **Over-limit billing.** On PAYG, anything above the free allowance is billed. A budget
   alert must be set from day one, just as we do on AWS today.

If we go this way, the recommended setup is a **PAYG tenancy with a $1 budget alert,
using only Always Free resources**: one A1 VM (2 OCPU / 12 GB), a block volume for k3s
state, a reserved public IP, and the Bastion service for operator access.

## What a move would cost us in work

Everything Flux manages (`clusters/`, `infrastructure/`, `apps/`) carries over unchanged.
The `cluster-vars` ConfigMap plus `sops-age` Secret contract was designed for exactly
this. All options other than Lightsail are arm64-friendly, which matches our current
images.

Only `infra/` and the operator scripts change:

| Concern | AWS today | OCI equivalent | GCP equivalent |
| --- | --- | --- | --- |
| Network | VPC, public subnet, SG 80/443 | VCN, public subnet, NSG 80/443 | VPC, subnet, firewall rules |
| Node self-healing | ASG of 1 + Spot | Single instance, recreated by `tofu apply` (or an instance pool of 1) | MIG of 1 + Spot |
| Persistent state | EBS volume + DLM snapshots | Block volume + backup policy (5 free backups) | Persistent disk + snapshot schedule |
| Stable IP | Elastic IP claimed at boot | Reserved public IP | Static external IP |
| Node identity | Instance profile, IMDSv2 hop limit 1 | Instance principal (dynamic group) | Service account |
| SOPS key / kubeconfig | SSM Parameter Store | OCI Vault secret (free tier) | Secret Manager |
| Operator access | SSM Session Manager tunnel | OCI Bastion port-forwarding session | IAP TCP forwarding |
| State backend | S3 | OCI Object Storage (S3-compatible) | GCS |

Rough effort: rewriting `infra/platform` and `infra/bootstrap` for a new provider, plus
`scripts/tunnel.sh` / `kubeconfig.sh` / `sops-init.sh` and the OpenTofu tests, is a few
days of work. Downsizing on AWS is a one-line change.

## Recommendation (draft)

1. **Primary: OCI Always Free A1 on a PAYG tenancy.** About $0/month for 2 OCPU / 12 GB.
   Accept the risk that Oracle changes the terms again, and limit it the way we already do:
   the node is disposable, the state is backed up, and the GitOps tree is portable. Our
   fallback is the existing AWS code.
2. **Keep the AWS stack working as the fallback.** Don't delete it. If we stay on AWS, the
   cheapest sensible change is `t4g.small` Spot (~$13/month) if apps stay small, otherwise
   keep `t4g.medium` (~$19–20/month).
3. **Skip GCP and Azure.** They offer no free tier large enough for us and are no cheaper
   than AWS Spot. GCP `t2a-standard-2` Spot is the only interesting paid option, for its
   8 GB of RAM.

## Multi-cloud free-tier cluster (considered, rejected)

One idea was a 3-node HA control plane with each node on a different provider's free tier.
It's technically possible, since k3s supports WireGuard-meshed multicloud nodes, but
impractical:

- Outside Oracle, the free VMs have 1 GB of RAM, which is too small for a k3s server with
  etcd.
- Azure's free VMs last 12 months and AWS's free credits about 6, so the cluster would
  lose its quorum or start billing as the trials run out.
- etcd over the public internet, on shared-CPU VMs, is fragile.
- GCP's free tier includes only about 1 GB/month of outbound traffic.
- Volumes stay tied to one cloud, so an HA control plane doesn't make the apps HA.
- We'd run three IaC providers, three IAM models and three billing setups.

An Oracle-only multi-node design gets the useful part (surviving the loss of one VM) for
$0. See [oracle-cloud-design.md](oracle-cloud-design.md).

## Open questions

- Is a dependency on a free tier acceptable, given that Oracle changed its terms
  unilaterally this year?
- Which OCI home region? This is permanent, and A1 capacity varies a lot by region.
- Before building, confirm with Oracle in writing that PAYG tenancies are exempt from idle
  reclamation and which A1 limit applies to them.
- Should goal 1 in [architecture.md](architecture.md) ("a Kubernetes cluster on AWS") be
  reworded as provider-neutral?

## Sources

- Oracle, [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
- InfoQ, [Oracle Quietly Halves Free Tier Ampere A1 Compute Limits](https://www.infoq.com/news/2026/07/oracle-cloud-free-tier-limits/)
- Linuxiac, [Oracle Quietly Cuts Free Tier Ampere A1 Resources in Half](https://linuxiac.com/oracle-quietly-cuts-free-tier-ampere-a1-resources-in-half/)
- DEV Community, [Oracle Free Tier Limits 2026: The A1 Halving](https://dev.to/tinyvpslab/oracle-free-tier-limits-2026-the-a1-halving-15ki)
- Jason Finance, [Oracle "Out of host capacity" and PAYG](https://jason-finance.com/en/oracle-out-of-host-capacity/)
- AWS re:Post, [EC2 T4g free trial extension](https://repost.aws/articles/ARi_gf6vo6TuqNtMQdiYPKyA/announcing-amazon-ec2-t4g-free-trial-extension)
- Holori, [t4g.medium us-east-1 prices](https://calculator.holori.com/aws/ec2/t4g.medium/us-east-1)
- DevZero, [t4g.medium](https://www.devzero.io/instances/aws/t4g.medium)
- CloudBurn, [Amazon Lightsail pricing 2026](https://cloudburn.io/blog/amazon-lightsail-pricing)
- Yangworks, [GCP free tier e2-micro (2026)](https://yangworks.dev/guides/google-cloud-free-tier-e2-micro)
- Holori, [GCP t2a-standard-2](https://calculator.holori.com/gcp/vm/t2a-standard-2) and [e2-medium](https://calculator.holori.com/gcp/vm/e2-medium)
- Yangworks, [Azure free account VMs (2026)](https://yangworks.dev/guides/azure-free-account-vm)
- Holori, [Azure B2pls v2](https://calculator.holori.com/azure/vm/standard-b2pls-v2/eastus)
- Economize, [Azure B2pts v2](https://www.economize.cloud/resources/azure/pricing/virtual-machine/b2ptsv2/)
