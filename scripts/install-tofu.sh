#!/usr/bin/env bash
# Installs OpenTofu into ~/.local/bin, for AWS CloudShell or any other x86-64
# Linux shell. Uses the same version as .github/workflows/infrastructure.yaml.
#
# Usage: scripts/install-tofu.sh
set -euo pipefail

version=1.13.11
# From tofu_1.13.11_SHA256SUMS on the release page.
sha256=a1a6709a90d0e83a8ad8108df9a1aeec7e9d33127670e5a4ccbe244125a79e44

[ "$(uname -sm)" = "Linux x86_64" ] || { echo "error: this installs the Linux x86-64 build only" >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL -o "$work/tofu.tar.gz" "https://github.com/opentofu/opentofu/releases/download/v$version/tofu_${version}_linux_amd64.tar.gz"
echo "$sha256  $work/tofu.tar.gz" | sha256sum --check --quiet
tar -xzf "$work/tofu.tar.gz" -C "$work" tofu
mkdir -p ~/.local/bin
mv "$work/tofu" ~/.local/bin/tofu
~/.local/bin/tofu version
