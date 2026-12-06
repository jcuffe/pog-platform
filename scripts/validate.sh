#!/usr/bin/env bash
# Offline checks for the whole repository. CI runs this same script.
#
# Requires: tofu, kubectl, kubeconform, shellcheck
# Optional: KUBECONFORM_SCHEMA_DIR to use a local CRD schema mirror instead of
#           the datreeio/CRDs-catalog on GitHub.
set -euo pipefail
cd "$(dirname "$0")/.."

for cmd in tofu kubectl kubeconform shellcheck; do
  command -v "$cmd" >/dev/null || {
    echo "error: $cmd is required" >&2
    exit 1
  }
done

section() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------------------
section "OpenTofu: formatting"
tofu fmt -check -recursive -diff infra

for stack in infra/bootstrap infra/platform; do
  section "OpenTofu: validate $stack"
  tofu -chdir="$stack" init -backend=false -input=false >/dev/null
  tofu -chdir="$stack" validate
done

section "OpenTofu: tests (mocked AWS provider)"
tofu -chdir=infra/platform test

# ---------------------------------------------------------------------------
section "Shell: node bootstrap script (rendered) and operator scripts"
cat >"$tmp/render.tf" <<'EOF'
output "user_data" {
  value = templatefile(var.template, {
    name = "pog", region = "us-east-1", public_ip = "203.0.113.10",
    eip_allocation_id = "eipalloc-0123456789abcdef0", data_volume_id = "vol-0123456789abcdef0",
    data_volume_serial = "vol0123456789abcdef0", k3s_version = "v1.37.3+k3s1",
    domain = "example.com", acme_email = "ops@example.com",
    git_repository_url = "https://github.com/example/repo", git_branch = "master",
    cluster_path = "clusters/pog", ssm_param_sops_age_key = "/pog/flux/sops-age-key",
    ssm_param_kubeconfig = "/pog/k3s/kubeconfig",
  })
}
variable "template" { type = string }
EOF
tofu -chdir="$tmp" init -input=false >/dev/null
tofu -chdir="$tmp" apply -auto-approve -input=false \
  -var "template=$PWD/infra/platform/templates/user-data.sh.tftpl" >/dev/null
tofu -chdir="$tmp" output -raw user_data >"$tmp/user-data.sh"
shellcheck -s bash "$tmp/user-data.sh"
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

# Directories with a kustomization.yaml are built (as Flux would) and the
# output validated; Flux Kustomization files under clusters/ are validated
# as-is (Flux generates the kustomization for clusters/<name> itself).
find . -name kustomization.yaml -not -path './.git/*' -print0 | sort -z |
  while IFS= read -r -d '' k; do
    dir=$(dirname "$k")
    echo "-- $dir"
    kubectl kustomize "$dir" | kubeconform "${kubeconform_args[@]}" -
  done
find clusters -maxdepth 2 -name '*.yaml' -not -path '*/flux-system/*' -print0 |
  xargs -0 kubeconform "${kubeconform_args[@]}"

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
