#!/usr/bin/env bash
# Fetches the cluster's admin kubeconfig from SSM Parameter Store, where the
# node publishes it at boot, and points it at the local end of the SSM tunnel
# (scripts/tunnel.sh).
#
# Usage: scripts/kubeconfig.sh [output-file]   (default: ~/.kube/<name>.yaml)
#   export KUBECONFIG=~/.kube/pog.yaml   # or merge it into ~/.kube/config
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws kubectl

out=${1:-$HOME/.kube/$POG_NAME.yaml}
port=${POG_LOCAL_PORT:-6443}

mkdir -p "$(dirname "$out")"
umask 077
aws ssm get-parameter --name "$POG_PARAM_KUBECONFIG" --with-decryption \
  --query Parameter.Value --output text >"$out"

kubectl --kubeconfig "$out" config set-cluster default --server="https://127.0.0.1:$port" >/dev/null
# k3s names its cluster, user and context "default". Rename them so this file
# can be merged with other kubeconfigs without collisions (portable sed -E).
sed -E -i.bak "s/^([ -]*(name|cluster|user|current-context): )default\$/\1$POG_NAME/" "$out"
rm -f "$out.bak"

echo "Wrote $out (context '$POG_NAME', server https://127.0.0.1:$port)."
echo "Start the tunnel in another terminal with: scripts/tunnel.sh"
