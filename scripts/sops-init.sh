#!/usr/bin/env bash
# Creates the cluster's SOPS age key (once), stores the private key in SSM
# Parameter Store, and writes the public key into .sops.yaml.
#
# Run it once, before scripts/bootstrap-flux.sh. It is safe to
# re-run: an existing key is reused, never replaced.
#
# Usage: scripts/sops-init.sh
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
need aws age-keygen

repo_root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
umask 077

if aws ssm get-parameter --name "$POG_PARAM_SOPS_AGE_KEY" --with-decryption \
  --query Parameter.Value --output text >"$tmp/age.key" 2>"$tmp/err"; then
  echo "Using the existing age key in SSM parameter $POG_PARAM_SOPS_AGE_KEY"
elif ! grep -q ParameterNotFound "$tmp/err"; then
  die "could not read SSM parameter $POG_PARAM_SOPS_AGE_KEY: $(cat "$tmp/err")"
else
  echo "Generating a new age key and storing it in SSM parameter $POG_PARAM_SOPS_AGE_KEY"
  rm -f "$tmp/age.key" # age-keygen refuses to overwrite the (empty) file left by the failed read
  age-keygen -o "$tmp/age.key"
  aws ssm put-parameter --name "$POG_PARAM_SOPS_AGE_KEY" --type SecureString \
    --description "SOPS age private key for the $POG_NAME cluster (Flux decryption)" \
    --value "file://$tmp/age.key" >/dev/null
fi

recipient=$(age-keygen -y "$tmp/age.key")

cat >"$repo_root/.sops.yaml" <<EOF
# SOPS encryption rules for this repository (written by scripts/sops-init.sh).
#
# Any file named *.sops.yaml has its Secret data/stringData encrypted with the
# cluster's age public key. The matching private key lives only in SSM
# Parameter Store ($POG_PARAM_SOPS_AGE_KEY), where scripts/bootstrap-flux.sh
# (and you, when editing) read it.
creation_rules:
  - path_regex: .*\.sops\.ya?ml$
    encrypted_regex: ^(data|stringData)$
    age: $recipient
EOF

cat <<EOF

Public key: $recipient
Wrote .sops.yaml. Commit it.

Keep an offline backup of the private key (e.g. in your password manager).
Without it, the encrypted secrets in git can't be recovered:
  aws ssm get-parameter --name $POG_PARAM_SOPS_AGE_KEY --with-decryption --query Parameter.Value --output text
EOF
