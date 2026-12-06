#!/usr/bin/env bash
# Opens a root-capable shell on the node through SSM Session Manager (there
# is no SSH). Useful for reading /var/log/pog-bootstrap.log or running
# `sudo k3s kubectl ...` when the tunnel isn't available.
#
# Usage: scripts/shell.sh
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws session-manager-plugin

exec aws ssm start-session --target "$(node_instance_id)"
