#!/usr/bin/env bash
# Forwards the Kubernetes API (node port 6443) to localhost through SSM
# Session Manager. No inbound port is open on the node; access is governed by
# your AWS IAM credentials. Leave it running while you use kubectl or flux.
#
# Usage: scripts/tunnel.sh            (local port: $POG_LOCAL_PORT, default 6443)
# Needs the AWS CLI and the Session Manager plugin:
#   https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws session-manager-plugin

port=${POG_LOCAL_PORT:-6443}
instance=$(node_instance_id)

echo "Tunnelling localhost:$port -> $instance:6443 (Ctrl-C to stop)"
exec aws ssm start-session --target "$instance" \
  --document-name AWS-StartPortForwardingSession \
  --parameters "portNumber=6443,localPortNumber=$port"
