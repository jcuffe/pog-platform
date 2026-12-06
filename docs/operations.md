# Operations runbook

All scripts read `POG_NAME` (default `pog`) and use your normal AWS CLI configuration
(`AWS_PROFILE`, `AWS_REGION`).

## Accessing the cluster

| Task | Command |
| --- | --- |
| Tunnel the Kubernetes API to `localhost:6443` (leave it running) | `scripts/tunnel.sh` |
| Fetch the kubeconfig to `~/.kube/pog.yaml` | `scripts/kubeconfig.sh` |
| Shell on the node (no SSH; goes through SSM) | `scripts/shell.sh` |
| Use a different local port | `POG_LOCAL_PORT=16443 scripts/tunnel.sh` (and the same variable for `kubeconfig.sh`) |

The kubeconfig holds cluster-admin credentials. It is stored as an encrypted
SecureString parameter (`/pog/k3s/kubeconfig`), so reading it requires AWS IAM access.
It changes only if the cluster's data volume is replaced, so re-run `kubeconfig.sh`
after a restore.

## Deploying an application

1. Copy the example: `cp -r apps/hello apps/myapp`. Rename the resources and namespace,
   and set the image.
2. Add `- myapp` to `apps/kustomization.yaml`.
3. Expose it with an Ingress for `myapp.${DOMAIN}` and the annotation
   `cert-manager.io/cluster-issuer: letsencrypt-prod`. The wildcard DNS record already
   resolves the name, and cert-manager fetches a certificate on its own.
4. Commit and push. Flux applies it within about a minute. To apply it immediately:

   ```bash
   flux reconcile kustomization apps --with-source
   ```

**Images must run on arm64.** Build multi-arch images, for example:

```bash
docker buildx build --platform linux/arm64,linux/amd64 -t ghcr.io/OWNER/myapp:1.0.0 --push .
```

For a private registry, commit a SOPS-encrypted `kubernetes.io/dockerconfigjson` Secret
and reference it in `imagePullSecrets`.

**Resource requests matter.** On a 4 GiB node, roughly 2 GiB is left for apps once the
control plane (reserved through kubelet flags), Flux, Traefik, cert-manager, CoreDNS and
metrics-server take their share. Set `requests` and memory
`limits` on every container. `kubectl top pods -A` shows real usage.

**Persistent data.** A `PersistentVolumeClaim` with no `storageClassName` gets the k3s
`local-path` default. It lives on the data volume and is covered by the daily snapshots.

**Apps in other repositories.** To deploy an app from its own repository, add a
`GitRepository` and `Kustomization` for it under `clusters/pog/`. Point it at that repo's
deploy directory, with `targetNamespace` and `serviceAccountName` to fence it in.

**Literal `${...}` in manifests.** Flux substitutes cluster-vars into everything under
`infrastructure/configs` and `apps`. Mark a resource that contains a literal `${...}`
(a shell script in a ConfigMap, say) with the annotation
`kustomize.toolkit.fluxcd.io/substitute: disabled`.

## Secrets (SOPS + age)

The repository is public: **never commit a plaintext Secret.** CI fails if you do.

Encrypting needs only the public key, which is in `.sops.yaml`. Any file named
`*.sops.yaml` is encrypted:

```bash
kubectl -n myapp create secret generic myapp-env --from-file=API_KEY=./api-key.txt \
  --dry-run=client -o yaml > apps/myapp/secret.sops.yaml
```

```bash
sops -e -i apps/myapp/secret.sops.yaml
```

Then list `secret.sops.yaml` in the app's `kustomization.yaml`, commit and push.

Viewing or editing an encrypted file needs the private key, which lives in SSM:

```bash
export SOPS_AGE_KEY=$(aws ssm get-parameter --name /pog/flux/sops-age-key --with-decryption --query Parameter.Value --output text)
```

```bash
sops edit apps/myapp/secret.sops.yaml
```

To rotate the key: run `age-keygen`, add the new recipient to `.sops.yaml`, run
`sops updatekeys` on every `*.sops.yaml`, overwrite the SSM parameter, update the
in-cluster `flux-system/sops-age` Secret (or replace the node), then drop the old
recipient.

## Upgrades

| What | How | Impact |
| --- | --- | --- |
| **k3s / Kubernetes** | Bump `k3s_version` in `terraform.tfvars`, one minor version at a time, then `tofu apply`. | The node is replaced: about 3–6 minutes of downtime. Cluster state carries over on the data volume. |
| **Ubuntu image** | New Canonical AMIs show up in `tofu plan` as a launch template change. Apply to roll the node, or pin `ami_id` to defer. Between replacements, `unattended-upgrades` applies security patches. | Node replacement |
| **Flux** | With the new `flux` CLI: `flux install --export --components=source-controller,kustomize-controller,helm-controller,notification-controller > clusters/pog/flux-system/gotk-components.yaml`, then commit. Flux upgrades itself. | Brief controller restart; apps keep running |
| **Traefik / cert-manager** | Bump `ref.tag` in the `OCIRepository` (`infrastructure/controllers/*.yaml`) after reading the chart's release notes. | Rolling restart |
| **AWS provider** | `tofu -chdir=infra/platform init -upgrade`, then commit `.terraform.lock.hcl` (likewise in `infra/bootstrap`). | None |

Consider enabling [Renovate](https://docs.renovatebot.com/) on the repository. It opens
pull requests for chart tags, image tags, provider versions and the Flux manifests.

**Spot or On-Demand:** set `use_spot = false` (or `true`) and run `tofu apply`. The node
is replaced.

**Replace the node by hand** (for example, if it is wedged):

```bash
aws autoscaling terminate-instance-in-auto-scaling-group --no-should-decrement-desired-capacity --instance-id "$(source scripts/lib.sh && node_instance_id)"
```

## Backups and restore

Data Lifecycle Manager snapshots the data volume daily at 05:00 UTC and keeps
`data_volume_snapshot_retention` (default 7) snapshots. The volume holds the whole
cluster: k3s state, the CA and certificates, and PersistentVolumes. The rendered
desired state also lives in git.

To restore the cluster to a snapshot:

1. List snapshots:

   ```bash
   aws ec2 describe-snapshots --owner-ids self --filters Name=tag:Name,Values=pog-data --query 'reverse(sort_by(Snapshots,&StartTime))[].[SnapshotId,StartTime]' --output table
   ```

2. Create a volume from it **in the node's AZ**:

   ```bash
   aws ec2 create-volume --snapshot-id snap-XXXX --availability-zone us-east-1a --volume-type gp3 --encrypted
   ```

3. Swap it in for the current volume in OpenTofu state, then apply. The changed volume ID
   in the boot script replaces the node, and the new node mounts the restored volume.

   ```bash
   tofu -chdir=infra/platform state rm aws_ebs_volume.data
   ```

   ```bash
   tofu -chdir=infra/platform import aws_ebs_volume.data vol-NEWID
   ```

   ```bash
   tofu -chdir=infra/platform apply
   ```

4. Check the cluster, then delete the old volume by hand. Until then it is still tagged
   for daily snapshots.

**Rebuilding from nothing.** If the volume and all snapshots are lost, a fresh volume
produces a brand-new cluster that Flux repopulates from git. Only PersistentVolume data
and the kubeconfig credentials are lost.

## Troubleshooting

| Symptom | Look at |
| --- | --- |
| Node up but no cluster | `scripts/shell.sh`, then `sudo tail -n 100 /var/log/pog-bootstrap.log` and `sudo cloud-init status --long` |
| Boot stopped before Flux (e.g. the SOPS key was missing) | Fix the cause, then re-run the boot script on the node: `sudo /var/lib/cloud/instance/scripts/part-001`. It is idempotent. |
| Flux not applying changes | `flux get all -A`, `flux events -A`, `flux logs --level=error` |
| `infra-configs`/`apps` fail with *secret sops-age not found* | Run `scripts/sops-init.sh`, then re-run the boot script as above |
| No HTTPS certificate | `kubectl get certificate,certificaterequest,order,challenge -A`, then `kubectl describe challenge -A`. The usual cause is DNS not delegated yet (`dig hello.<domain>` must return the Elastic IP). After a failure cert-manager backs off; `cmctl renew -n <ns> <certificate>` retries now. |
| Tunnel fails | Is there an in-service instance? `aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names pog-node`. Is the Session Manager plugin installed? |
| Node replaced but not coming back | The new node waits up to 15 minutes for the old one to release the data volume. Check the volume's attachment in the EC2 console and the bootstrap log. |
| Out of memory | `kubectl top pods -A`, `kubectl describe node pog` (pressure conditions). Consider `t4g.large` in `instance_types`. |

## Recovering bootstrap state

`infra/bootstrap` keeps its state locally, and the state describes only the state bucket.
On a new machine, or if the file is lost, re-adopt the bucket:

```bash
tofu -chdir=infra/bootstrap init
```

```bash
tofu -chdir=infra/bootstrap import aws_s3_bucket.state "pog-tfstate-$(aws sts get-caller-identity --query Account --output text)-us-east-1"
```

```bash
tofu -chdir=infra/bootstrap apply
```

## Using a private repository

Flux currently clones this repository anonymously. To make it private:

1. Create a read-only deploy key and store the private key in SSM.
2. Grant the node role `ssm:GetParameter` on it (`infra/platform/iam.tf`).
3. Have the boot script create the `flux-system` Secret (`identity`, `known_hosts`).
4. Switch `gotk-sync.yaml` to the SSH URL with `secretRef: {name: flux-system}`.

## Tearing down

The data volume and state bucket are protected by `prevent_destroy`. To remove the
platform but keep the data volume:

```bash
tofu -chdir=infra/platform state rm aws_ebs_volume.data
```

```bash
tofu -chdir=infra/platform destroy
```

Then delete what OpenTofu doesn't own: the two SSM parameters (`/pog/flux/sops-age-key`,
`/pog/k3s/kubeconfig`), the DLM snapshots and the kept volume. Keep a copy of the age key
for as long as you want to read the secrets in git.
