#!/usr/bin/env bash
# Writes a kubeconfig for the EKS cluster. It holds no credentials: kubectl
# asks the AWS CLI for a short-lived token on every use, so access follows
# your AWS IAM identity.
#
# Usage: scripts/kubeconfig.sh       (output: $POG_KUBECONFIG, default ~/.kube/<name>.yaml)
#   export KUBECONFIG=~/.kube/pog.yaml
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws kubectl

mkdir -p "$(dirname "$POG_KUBECONFIG")"
aws eks update-kubeconfig --name "$POG_NAME" --alias "$POG_NAME" --kubeconfig "$POG_KUBECONFIG"
kubectl --kubeconfig "$POG_KUBECONFIG" get --raw /readyz >/dev/null ||
  die "the API refused or did not answer. Is your IAM user in cluster_admin_users (infra/platform/variables.tf)?"
echo "Connected. Run: export KUBECONFIG=$POG_KUBECONFIG"
