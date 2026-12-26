#!/usr/bin/env bash
# Hands the EKS cluster over to Flux. Creates the only two objects that don't
# come from git, then installs Flux, which builds everything else:
#   flux-system/cluster-vars  ConfigMap of OpenTofu values for ${VAR} substitution
#   flux-system/sops-age      Secret with the age key that decrypts *.sops.yaml
#
# The age key goes from SSM straight to the cluster, never through OpenTofu
# state. Run this after `tofu apply`, and again whenever `domain`,
# `acme_email` or `vpc_cidr` changes. It is safe to re-run.
#
# Usage: scripts/bootstrap-flux.sh
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws git jq kubectl tofu

repo_root=$(cd "$(dirname "$0")/.." && pwd)
flux_dir="$repo_root/clusters/$POG_NAME/flux-system"
[ -d "$flux_dir" ] || die "$flux_dir does not exist"

# Flux pulls from GitHub, not from this checkout, so its branch must exist.
sync=$flux_dir/gotk-sync.yaml
url=$(sed -nE 's/^ +url: +(.*)$/\1/p' "$sync")
branch=$(sed -nE 's/^ +branch: +(.*)$/\1/p' "$sync")
git ls-remote --exit-code --heads "$url" "$branch" >/dev/null ||
  die "Flux tracks branch '$branch' of $url, which doesn't exist or can't be read"

vars=$(tofu -chdir="$repo_root/infra/platform" output -json cluster_vars) ||
  die "could not read the OpenTofu outputs; run 'tofu apply' in infra/platform first"
[ "$(jq -r .CLUSTER_NAME <<<"$vars")" = "$POG_NAME" ] ||
  die "POG_NAME is '$POG_NAME' but the OpenTofu stack is for '$(jq -r .CLUSTER_NAME <<<"$vars")'"

age_key=$(aws ssm get-parameter --name "$POG_PARAM_SOPS_AGE_KEY" --with-decryption \
  --query Parameter.Value --output text) ||
  die "could not read $POG_PARAM_SOPS_AGE_KEY; run scripts/sops-init.sh first"

"$repo_root/scripts/kubeconfig.sh"
export KUBECONFIG=$POG_KUBECONFIG

echo "Creating the Flux prerequisites"
kubectl create namespace flux-system --dry-run=client -o yaml | kubectl apply -f -
jq '{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "cluster-vars", namespace: "flux-system"}, data: .}' \
  <<<"$vars" | kubectl apply -f -
# Server-side apply keeps a copy of the key out of the last-applied annotation.
printf '%s\n' "$age_key" |
  kubectl -n flux-system create secret generic sops-age --from-file=age.agekey=/dev/stdin \
    --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
unset age_key

# The first pass installs the CRDs; the GitRepository and Kustomization in the
# same bundle can be rejected until those are established, so apply twice.
# After this, Flux manages itself from git (including its own upgrades).
echo "Installing Flux"
kubectl apply --server-side --force-conflicts -k "$flux_dir" >/dev/null 2>&1 || true
kubectl wait --for=condition=Established --timeout=180s \
  crd/gitrepositories.source.toolkit.fluxcd.io crd/kustomizations.kustomize.toolkit.fluxcd.io
kubectl apply --server-side --force-conflicts -k "$flux_dir" >/dev/null

echo "Flux is reconciling $branch. Watch it with: flux get kustomizations --watch"
