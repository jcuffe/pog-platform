# Operations runbook

Where this runbook says `tofu apply`, use the
[infrastructure workflow](deployments.md).

All scripts read `POG_NAME` (default `pog`) and use your normal AWS CLI configuration
(`AWS_PROFILE`, `AWS_REGION`).

## Accessing the cluster

```bash
scripts/kubeconfig.sh
```

```bash
export KUBECONFIG=~/.kube/pog.yaml
```

The kubeconfig holds no credentials: `kubectl` gets a short-lived token from the AWS CLI
each time. Two things control access:

- **Network:** your public IP must be in `api_allowed_cidrs`. If it changes, update
  `platform.tfvars` and [run the workflow](deployments.md#settings).
- **Identity:** the IAM identity that created the cluster is its administrator. Grant
  others access with `aws_eks_access_entry` and `aws_eks_access_policy_association`.

There is no SSH. To inspect a node, start a debug pod on it:

```bash
kubectl debug node/NODE_NAME -it --image=public.ecr.aws/amazonlinux/amazonlinux:2023
```

## Deploying an application

1. Copy the example: `cp -r apps/hello apps/myapp`. Rename the resources and namespace,
   and set the image.
2. Add `- myapp` to `apps/kustomization.yaml`.
3. Give it a hostname: in `infrastructure/configs/gateway.yaml`, copy the `hello` listener
   and change its name, `hostname`, certificate name and namespace label. In the app's
   `route.yaml`, set `sectionName` to the listener's name and `hostnames` to match. DNS
   already resolves every name under the domain, and cert-manager fetches the certificate.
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

**Keep it available.** Run two replicas with a `topologySpreadConstraints` on
`kubernetes.io/hostname`, as `apps/hello` does. Spot nodes come and go, and a single
replica is down while it restarts elsewhere.

**Resource requests and pod slots matter.** Nodes are small: set `requests` and memory
`limits` on every container, and watch the pod count
([capacity](architecture.md#capacity)). `kubectl top pods -A` shows real usage, and this
counts pods:

```bash
kubectl get pods -A --field-selector=status.phase=Running --no-headers | wc -l
```

**Persistent data** needs a storage driver first: see
[Adding persistent storage](#adding-persistent-storage).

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
in-cluster Secret with `scripts/bootstrap-flux.sh`, then drop the old recipient.

## Upgrades

| What | How | Impact |
| --- | --- | --- |
| **Node OS patches** | Automatic, on `node_patch_schedules` (09:00 UTC: On-Demand on Tuesdays, Spot on Wednesdays). | Nodes are replaced one at a time |
| **Kubernetes** | Bump `kubernetes_version` one minor version at a time, then `tofu apply`. This upgrades the control plane, then the nodes. Update the add-ons afterwards. | Nodes are replaced |
| **EKS add-ons** | [EKS never updates them by itself](https://docs.aws.amazon.com/eks/latest/userguide/updating-an-add-on.html). Set versions in `addon_versions` and run `tofu apply`; the command below lists them. | Rolling restart |
| **Flux** | With the new `flux` CLI: `flux install --export --components=source-controller,kustomize-controller,helm-controller,notification-controller > clusters/pog/flux-system/gotk-components.yaml`, then commit. Flux upgrades itself. | Brief controller restart; apps keep running |
| **Traefik / cert-manager** | Bump `ref.tag` in the `OCIRepository` (`infrastructure/controllers/*.yaml`) after reading the chart's release notes. | Rolling restart |
| **Gateway API** | Bump the `gateway-api` tag in `clusters/pog/infrastructure.yaml`, to a version that both Traefik and cert-manager support. | None |
| **AWS provider** | `tofu -chdir=infra/platform init -upgrade`, then commit `.terraform.lock.hcl`. | None |

```bash
aws eks describe-addon-versions --kubernetes-version 1.37 --addon-name coredns --query 'addons[0].addonVersions[].[addonVersion,compatibilities[0].defaultVersion]' --output table
```

Kubernetes 1.37 is in standard support
[until 1 December 2027](https://docs.aws.amazon.com/eks/latest/userguide/kubernetes-versions.html).
If nobody has upgraded by then, EKS upgrades the control plane itself, so plan ahead of
that date.

**Check that patching works** after the first scheduled run:

```bash
aws eks list-updates --name pog --nodegroup-name pog-on-demand
```

```bash
aws eks list-updates --name pog --nodegroup-name pog-spot
```

**Two nodes during updates.** Each update removes a node before adding its replacement, so
the platform runs on two nodes for a few minutes. That fits the default EC2 quotas. With
higher quotas, `node_update_strategy = "DEFAULT"` adds
[up to two nodes per zone](https://docs.aws.amazon.com/eks/latest/userguide/managed-node-update-behavior.html)
first: up to 12 Spot vCPUs and 6 On-Demand. The extra On-Demand hours can exceed the free
trial, which covers one node.

**Changing capacity.** Edit `on_demand_node_count`, `spot_node_count` or `instance_types`
and run `tofu apply`. Changing the instance type, or the number of On-Demand nodes (which
moves the groups to different zones), replaces node groups, so expect an outage of several
minutes.

## Adding persistent storage

Nothing needs a disk yet, so the EBS CSI driver isn't installed. When an app does:

1. Add the `aws-ebs-csi-driver` and `eks-pod-identity-agent` add-ons in
   `infra/platform/cluster.tf`, with a Pod Identity role for the driver. Both run a pod on
   every node, so recheck [capacity](architecture.md#capacity).
2. Add a default gp3 `StorageClass` under `infrastructure/configs/`.
3. Decide on backups before storing anything you can't lose. Nothing is backed up today,
   because the whole cluster can be rebuilt from git.

An EBS volume lives in one availability zone, so a pod using one can only run on nodes in
that zone.

## Rebuilding

The cluster holds no unique data: everything comes from git, OpenTofu and the age key in
SSM. To rebuild it, run `tofu apply` and then `scripts/bootstrap-flux.sh`. Certificates are
issued again, so repeated rebuilds can hit Let's Encrypt's production rate limits; use the
`letsencrypt-staging` issuer while experimenting.

## Troubleshooting

| Symptom | Look at |
| --- | --- |
| `kubectl` times out | Your IP isn't in `api_allowed_cidrs` (`curl https://checkip.amazonaws.com`). |
| `kubectl` says unauthorized | `aws sts get-caller-identity`: it must be the identity that created the cluster, or one with an access entry. |
| Node group stuck creating | `aws eks describe-nodegroup --cluster-name pog --nodegroup-name pog-spot --query nodegroup.health`. Usual causes: the vCPU quota, or no Spot capacity (add `instance_types` or set `on_demand_node_count = 3` and `spot_node_count = 0`, which needs 6 On-Demand vCPUs). |
| `tofu apply` fails because the Spot role already exists | Set `create_spot_service_linked_role = false`. |
| Pods stuck `Pending` | `kubectl describe pod`. *Too many pods* means the nodes are out of pod slots: raise `spot_node_count`. |
| Flux not applying changes | `flux get all -A`, `flux events -A`, `flux logs --level=error` |
| `infra-configs`/`apps` fail with *secret sops-age not found* | Run `scripts/bootstrap-flux.sh` again. |
| Site unreachable | Target health: `aws elbv2 describe-target-health --target-group-arn ARN`. Unhealthy targets mean Traefik isn't running or its NodePorts don't match `loadbalancer.tf`. |
| App returns 404 | `kubectl describe httproute -n myapp`. `NotAllowedByListeners` means the namespace label doesn't match the app's listener in `gateway.yaml`. |
| No HTTPS certificate | `kubectl get certificate,certificaterequest,order,challenge -A`, then `kubectl describe challenge -A`. The usual cause is DNS not delegated yet (`dig hello.<domain>` must return the load balancer's addresses). |

## Using a private repository

Flux currently clones this repository anonymously. To make it private:

1. Create a read-only deploy key.
2. Create the `flux-system` Secret in the cluster (`identity`, `known_hosts`), for example
   from SSM in `scripts/bootstrap-flux.sh`.
3. Switch `gotk-sync.yaml` to the SSH URL with `secretRef: {name: flux-system}`.

## Tearing down

Do these in order. The first step stops almost all charges, and you can stop there if you
expect to come back.

1. **Destroy the platform.** Go to **Actions → infrastructure → Run workflow**, select
   **Destroy the whole platform**, and approve both jobs after reading the plan. If deleting
   the Route53 zone fails because it still has records, delete those records in the console
   and run it again.
2. **Delete the SOPS key**, which OpenTofu doesn't own: the SSM parameter
   `/pog/flux/sops-age-key`. First save a copy, or the encrypted secrets in git can never be
   read again.
3. **Delete the state bucket and GitHub's access**, once the platform is gone. Nothing checks
   that for you, and without the state OpenTofu can't destroy the platform. As `pog.admin`:

   1. In S3, open the bucket whose name starts with `pog-tfstate-`. Save a copy of
      `config/platform.tfvars` if you want to reuse it.
   2. [Empty the bucket](https://docs.aws.amazon.com/AmazonS3/latest/userguide/empty-bucket.html).
      This can't be undone. CloudFormation can't delete a bucket that still holds anything.
   3. In CloudFormation, select the `pog-foundation` stack. Turn off its termination
      protection, then delete it. If it ends in `DELETE_FAILED`, empty the bucket again and
      repeat the deletion.
   4. Empty and delete the bucket that CloudFormation made for uploaded templates. Its name
      starts with `cf-templates-`.

To come back, start again from
[pre-bootstrap](aws-account.md#3-pre-bootstrap-create-the-state-bucket-and-githubs-access).
The new Route53 zone has different name servers, so the domain must be delegated again.
