# Oracle Cloud (OCI) design exploration

Status: **exploration, December 2026.** This builds on [hosting-options.md](hosting-options.md).
Nothing has been built, and no decision has been made.

## Goal

Run the platform on OCI's **Always Free** resources at **~$0/month**, with enough redundancy
that losing one machine doesn't take the platform down. The Flux/GitOps tree should stay as
close to today's as possible.

## The free resources we can draw on

These figures come from third-party coverage of Oracle's Always Free page, because Oracle's
own pages could not be fetched from the research environment. **Verify each one in the OCI
console before building.** Items marked ⚠ conflict between sources or were not confirmed.

| Resource | Allowance | Notes |
| --- | --- | --- |
| Ampere A1 (arm64) compute | 1,500 OCPU-h + 9,000 GB-h a month = **2 OCPU / 12 GB in total** | Cut from 4 / 24 in June 2026, with enforcement from 18 Aug 2026. Can be split across instances; minimum 1 OCPU each, so at most **2 A1 VMs**. Whether PAYG tenancies keep 4 / 24 is disputed. |
| AMD `VM.Standard.E2.1.Micro` | 2 instances, 1 GB each, a fraction of one OCPU | Too small for workloads. Possibly big enough for an etcd-only witness. |
| Block storage | **200 GB in total, boot volumes included**, plus 5 volume backups | Boot volume minimum is ⚠ 47 or 50 GB. Block volume minimum is ⚠ 50 GB. |
| Load balancing | 1 Flexible LB (10 Mbps) + **1 Network Load Balancer** | The NLB (layer 4) suits us: no bandwidth cap is quoted, and it preserves client IPs. |
| OKE (managed Kubernetes) | **Basic** clusters have no control-plane fee | Enhanced clusters cost ~$0.10/h. Basic has no SLA, no virtual nodes and ⚠ no workload identity. |
| Networking | VCNs, 10 TB/month outbound | ⚠ Reserved public IP pricing not confirmed. |
| Other | Bastion service, ⚠ Vault secrets, ⚠ ~20 GB Object Storage (S3-compatible) | Bastion was confirmed on Oracle's blog. The other two need checking. |

Constraints that hold whatever the design:

- **Home region only.** Always Free resources exist only in the region chosen at sign-up,
  and that choice is permanent. Pick one with **several availability domains and good A1
  capacity**, such as Ashburn, Phoenix or Chicago. In single-AD regions, the only spread
  available is across fault domains.
- **PAYG tenancy.** Upgrade to Pay As You Go (still $0 within the limits) to avoid idle
  reclamation and to get A1 capacity more reliably. Set a $1 budget alert on day one.
- **No headroom for a surge.** The two A1 VMs use the whole allowance. Any operation that
  briefly creates a third (node-pool upgrades with surge, blue/green node replacement)
  either fails with `LimitExceeded` or gets billed. Every rolling operation must be
  **replace-in-place: remove one, then add one**.

## Two ways to build it

### Option A: OKE Basic + 2 A1 workers (recommended)

```mermaid
flowchart LR
    user([Users]) -- "HTTPS *.domain" --> nlb[Network Load Balancer<br/>reserved public IP]
    subgraph oci[OCI home region, PAYG tenancy, Always Free only]
        cp[OKE Basic control plane<br/>managed by Oracle, free]
        subgraph vcn[VCN]
            nlb --> w1 & w2
            subgraph fd1[Fault domain 1]
                w1[A1 worker<br/>1 OCPU / 6 GB]
            end
            subgraph fd2[Fault domain 2]
                w2[A1 worker<br/>1 OCPU / 6 GB]
            end
        end
        bv[(Block volumes<br/>OCI CSI)] -.-> w1 & w2
        bastion[Bastion]
    end
    w1 & w2 -- "pull desired state" --> gh[(GitHub)]
    op([Operator]) -- "port-forward to API" --> bastion --> cp
```

- **Control plane:** managed by Oracle, free on the Basic tier. That means no etcd,
  quorum, witness node or control-plane memory on our machines.
- **Workers:** one node pool of 2 × `VM.Standard.A1.Flex` (1 OCPU / 6 GB each), placed in
  different fault domains (different ADs if the region has them). This uses the whole A1
  allowance.
- **Ingress:** Traefik as 2 replicas with pod anti-affinity. Its `LoadBalancer` Service is
  served by OKE's cloud controller as an **OCI NLB**, using the
  `oci.oraclecloud.com/load-balancer-type: nlb` annotation and
  `externalTrafficPolicy: Local`, with a reserved public IP. DNS (apex + wildcard) points
  at the NLB. cert-manager HTTP-01 works unchanged.
- **Storage:** OKE's built-in Block Volume CSI driver. A PV is a block volume that
  **follows its pod to the other node** if a node fails (in the same AD), which today's
  `local-path` volumes can't. The catch is budget: 2 boot volumes take ~100 GB, which
  leaves ~100 GB, so **about two 50 GB PVs at most**. Small or ephemeral data can use
  `local-path` on the boot volume.
- **Operator access:** private API endpoint, reached through an OCI Bastion port-forwarding
  session. This mirrors today's SSM tunnel, with nothing exposed. The simpler alternative
  is a public endpoint with a CIDR allowlist, where OCI IAM tokens authenticate `kubectl`.

**Why it's the better fit:** the control plane is HA and Oracle runs it. Both A1 VMs go to
workloads, giving 12 GB for apps versus today's ~2.5 GB after overhead. The cluster is
upstream Kubernetes (like EKS), not k3s.

**Trade-offs:**

- Oracle decides the Kubernetes version cadence: control-plane upgrades are required as
  versions leave support.
- Workers run Oracle Linux node images.
- Forum reports describe node pools stuck in `NEEDS_ATTENTION` or refusing to shrink, and
  worker boot volumes sometimes missing their Always Free status, so a small storage
  charge can appear. The $1 budget alert catches that.
- Basic has no SLA.

### Option B: self-managed k3s, 3 servers (2 A1 + 1 micro witness)

- 2 × A1 (1 OCPU / 6 GB) run as k3s servers with embedded etcd, and also run workloads.
- 1 × `E2.1.Micro` (1 GB) runs as an **etcd-only** k3s server
  (`--disable-apiserver --disable-controller-manager --disable-scheduler`), which k3s
  documents as a supported server role. It exists only to make up the 3-member quorum.
- Same NLB ingress design. Storage is `local-path` (node-bound), or Longhorn replicating
  across the two A1s, which costs memory and disk out of the 200 GB.
- ~1.5 GB of the 12 GB goes to control plane and etcd on each A1.

**Why consider it:** it stays on k3s, as today. We control versions, and it doesn't depend
on OKE's behaviour.

**Why not lead with it:** the witness is the weak point. etcd on a 1 GB machine with a
fraction of a CPU may miss heartbeats under load, so it would need testing. We'd be
running and upgrading etcd ourselves. Three boot volumes (~141–150 GB) leave only ~50 GB
of block storage. It needs the self-healing, SOPS-key and kubeconfig plumbing we built for
AWS, ported to OCI.

### Side by side

| | A: OKE Basic | B: k3s, 3 servers |
| --- | --- | --- |
| Monthly cost | ~$0 | ~$0 |
| Survives one VM failing | Yes (control plane is off-node) | Yes (2 of 3 etcd members remain) |
| RAM for apps | ~10–11 GB | ~8–9 GB |
| Spare block storage | ~100 GB (~2 PVs) | ~50 GB |
| Stateful pods move on node failure | Yes (block-volume CSI) | Only with Longhorn |
| Control-plane operations | Oracle | Us (etcd, upgrades, snapshots) |
| Change from today | Larger (new distro, CCM, CSI) | Smaller (still k3s) |

## What "highly available" means here, honestly

- **Covered:** one VM failing, hardware maintenance, a fault-domain outage, and rolling
  node replacement with no downtime for stateless apps.
- **Not covered:** a region outage, OCI account problems, or Oracle changing the free
  tier again. The answer to those stays the **tested rebuild path**: the GitOps tree is
  portable and the existing AWS stack is kept as the fallback.
- **N+1 sizing rule:** to survive losing a node, everything must fit on **one** node. In
  practice that means total app requests of no more than ~4.5–5 GB, which is still more
  than today's whole node. Stateless apps need ≥2 replicas, a PodDisruptionBudget and
  anti-affinity. Single-replica stateful apps have a few minutes of downtime while their
  volume re-attaches.
- **Databases:** a single-replica database on a block-volume PV is the simplest approach.
  ⚠ OCI's Always Free managed databases (Autonomous Database; MySQL HeatWave) are an option
  if an app can use them, which would keep data off our nodes entirely.

## What changes in this repository (Option A)

| Area | Today (AWS) | OCI |
| --- | --- | --- |
| `infra/bootstrap` | S3 state bucket | OCI Object Storage bucket via its S3-compatible API (OpenTofu `s3` backend with a custom endpoint), or keep the existing AWS bucket for pennies |
| `infra/platform` | VPC, ASG, EBS, EIP, SSM, DLM, Route53 | VCN + subnets (API endpoint, workers, LB) + NSGs; OKE Basic cluster; node pool (A1.Flex, 2 nodes across fault domains); reserved public IP; Bastion; budget; DNS (keep Route53, or OCI DNS) |
| Node boot script | Installs k3s, writes `cluster-vars` + `sops-age` | **Gone.** OpenTofu creates the `cluster-vars` ConfigMap (non-secret). `scripts/sops-init.sh` puts the `sops-age` Secret in once, so the key never enters state. |
| `clusters/` | `clusters/pog` | New `clusters/pog-oci/` pointing at the same `infrastructure/` and `apps/`, so both clusters can run side by side during cutover |
| `infrastructure/controllers/traefik.yaml` | ServiceLB on the node | NLB annotations, `externalTrafficPolicy: Local`, 2 replicas + anti-affinity, via a per-cluster patch |
| Extra controllers | metrics-server built into k3s | Add metrics-server (OKE Basic doesn't install it by default) |
| `cluster-vars` | `PUBLIC_IP`, `AWS_REGION`, … | `PUBLIC_IP` = NLB reserved IP; a provider-neutral `REGION` |
| Scripts | SSM tunnel / kubeconfig from SSM | `oci bastion` session + `oci ce cluster create-kubeconfig` |
| Tests | mocked AWS provider | mocked OCI provider: assert A1 totals ≤ 2 OCPU / 12 GB, storage ≤ 200 GB, Basic cluster type, no surge |

Rough effort is 3–5 days, including a side-by-side run and DNS cutover.

## Risks and mitigations

| Risk | Mitigation |
| --- | --- |
| Oracle changes Always Free terms again | The GitOps tree is portable; keep the AWS stack deployable; back up app data (Velero or app-level dumps) to storage outside OCI |
| A1 capacity unavailable at build or replace time | PAYG tenancy; pick a region with several ADs; retry; never delete a node before its replacement is confirmed possible |
| Idle reclamation | PAYG tenancy (to be confirmed in writing by Oracle) |
| Silent charges (surge nodes, mis-tagged boot volumes, over-allocation) | $1 budget alert; OpenTofu tests that enforce the free-tier totals; `maxSurge: 0` on the node pool |
| Free tier allows only 5 volume backups | Rotate the 5 (≈5 daily), and add app-level backups to Object Storage or an external bucket |
| OKE version deprecation forces upgrades | Track OKE's supported versions and upgrade quarterly; Flux keeps the workloads reproducible |

## Next steps

1. **Decide:** Option A (OKE) or B (k3s), and the home region.
2. **Create the tenancy** and upgrade it to PAYG. In the console, confirm the limits marked
   ⚠ above: the A1 totals for PAYG, the minimum boot and block volume sizes, reserved IP
   and NLB pricing, and Vault and Object Storage free allowances.
3. **Spike (half a day):** create the OKE Basic cluster and 2-node A1 pool by hand, deploy
   the `hello` app behind Traefik + NLB, kill a node, and watch failover and the bill.
4. Then write `infra/oci/` in OpenTofu, add `clusters/pog-oci/`, run both clusters side by
   side, and cut DNS over.

## Sources

- Oracle, [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm) (not reachable from the research environment)
- Oracle blog, [Always Free services portfolio](https://blogs.oracle.com/cloud-infrastructure/post/oracle-builds-out-their-portfolio-of-oracle-cloud-infrastructure-always-free-services)
- InfoQ, [Oracle Quietly Halves Free Tier Ampere A1 Limits](https://www.infoq.com/news/2026/07/oracle-cloud-free-tier-limits/)
- [What to do before August 18, 2026](https://www.cnelecar.com/blog/oracle-always-free-arm-limits-cut-2026/)
- Fastero, [OCI free tier, now 2 Arm OCPUs and 12 GB](https://fastero.com/blog/oracle-cloud-free-tier)
- Full Metal Brackets, [OCI free tier breakdown](https://fullmetalbrackets.com/blog/oci-free-tier-breakdown)
- CloudToolStack, [OKE guide](https://cloudtoolstack.com/learn/oci-kubernetes-oke-guide) and [Block storage guide](https://cloudtoolstack.com/learn/oci-block-storage-guide)
- [Oracle Cloud Free Tier for OKE](https://k8s.sudhanva.me/architecture/always-free/)
- Matt Scott, [Kubernetes on Oracle Cloud… for free](https://me.mattscott.cloud/kubernetes-on-oracle-cloud-for-free/)
- Oracle Customer Connect, [Cannot reduce node count in node pool (free tier)](https://community.oracle.com/customerconnect/discussion/705325/cannot-reduce-node-count-in-node-pool-free-tier)
- k3s, [Managing server roles](https://docs.k3s.io/installation/server-roles)
