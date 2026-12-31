#!/usr/bin/env bash
# Offline checks for the whole repository. CI runs this same script.
#
# Requires: tofu, cfn-lint, kubectl, kubeconform, shellcheck
# Optional: KUBECONFORM_SCHEMA_DIR to use a local CRD schema mirror instead of
#           the datreeio/CRDs-catalog on GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."

for cmd in tofu cfn-lint kubectl kubeconform shellcheck; do
  command -v "$cmd" >/dev/null || {
    echo "error: $cmd is required" >&2
    exit 1
  }
done

section() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# ---------------------------------------------------------------------------
section "OpenTofu: formatting"
tofu fmt -check -recursive -diff infra

section "OpenTofu: validate"
tofu -chdir=infra/platform init -backend=false -input=false >/dev/null
tofu -chdir=infra/platform validate

section "OpenTofu: tests (mocked AWS provider)"
tofu -chdir=infra/platform test

# ---------------------------------------------------------------------------
section "CloudFormation: foundation template"
cfn-lint --regions us-west-1 -- infra/bootstrap/foundation.yaml
echo "cfn-lint passed"

# ---------------------------------------------------------------------------
section "Shell: operator scripts"
shellcheck -x scripts/*.sh
echo "shellcheck passed"

# ---------------------------------------------------------------------------
section "Kubernetes: build and validate manifests"
schema_location=${KUBECONFORM_SCHEMA_DIR:-https://raw.githubusercontent.com/datreeio/CRDs-catalog/main}
kubeconform_args=(
  -strict -summary -ignore-missing-schemas
  -schema-location default
  -schema-location "$schema_location/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"
)

# Stand-ins for the cluster-vars that Flux substitutes, because schemas check
# the final values (a hostname can't contain "${DOMAIN}").
# shellcheck disable=SC2016 # literal ${VARS}, not shell expansions
substitute() {
  sed -e 's/${DOMAIN}/example.com/g' -e 's/${ACME_EMAIL}/admin@example.com/g' \
    -e 's/${CLUSTER_NAME}/pog/g' -e 's/${AWS_REGION}/us-west-1/g' -e 's|${VPC_CIDR}|10.0.0.0/16|g'
}

# Directories with a kustomization.yaml are built (as Flux would) and the
# output validated; Flux Kustomization files under clusters/ are validated
# as-is (Flux generates the kustomization for clusters/<name> itself).
find . -name kustomization.yaml -not -path './.git/*' -print0 | sort -z |
  while IFS= read -r -d '' k; do
    dir=$(dirname "$k")
    echo "-- $dir"
    kubectl kustomize "$dir" | substitute | kubeconform "${kubeconform_args[@]}" -
  done
find clusters -maxdepth 2 -name '*.yaml' -not -path '*/flux-system/*' -print0 |
  xargs -0 kubeconform "${kubeconform_args[@]}"

# ---------------------------------------------------------------------------
# The cluster's API is on the internet. Helm charts aren't rendered here, so
# this covers only what we write ourselves.
section "Access: nothing granted to anonymous users"
if grep -rnE 'system:(anonymous|unauthenticated)' clusters infrastructure apps; then
  echo "error: these manifests refer to anonymous users" >&2
  exit 1
fi
echo "no anonymous access found"

# ---------------------------------------------------------------------------
section "Secrets: no plaintext Secrets in this public repository"
status=0
while IFS= read -r -d '' f; do
  if grep -qE '^kind:[[:space:]]*Secret[[:space:]]*$' "$f" || [[ $f == *.sops.y*ml ]]; then
    if ! grep -qE '^sops:' "$f"; then
      echo "plaintext Secret (encrypt it with: sops -e -i $f): $f"
      status=1
    fi
  fi
done < <(find clusters infrastructure apps -type f \( -name '*.yaml' -o -name '*.yml' \) -print0)
[ "$status" -eq 0 ] && echo "no plaintext Secrets found"
exit "$status"
