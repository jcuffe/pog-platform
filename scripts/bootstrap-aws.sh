#!/usr/bin/env bash
# Creates, or removes, what OpenTofu needs before it can run from GitHub
# Actions: the state bucket and GitHub's role (infra/bootstrap).
#
# The bucket can't hold its own state until it exists. So `up` creates it with
# state on this computer and then moves that state into it, and `down` does the
# reverse. Both can be re-run if they are interrupted.
#
# Sign in as the pog.tofu user first: docs/aws-account.md.
#
# Usage: scripts/bootstrap-aws.sh up|down [-auto-approve]
set -euo pipefail
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
PATH=$HOME/.local/bin:$PATH
need aws jq tofu
cd "$(dirname "$0")/../infra/bootstrap"

action=${1:-}
[[ $action == up || $action == down ]] || die "usage: scripts/bootstrap-aws.sh up|down [-auto-approve]"
approve=("${@:2}")
# Fixed, because CloudShell sets this to whichever region the console shows.
export AWS_REGION=us-east-1
# CloudShell keeps only 1 GB, and the AWS provider needs most of that. State
# stays in this directory, which CloudShell does keep.
TF_DATA_DIR=$(mktemp -d)
export TF_DATA_DIR
trap 'rm -rf "$TF_DATA_DIR"' EXIT

who=$(aws sts get-caller-identity --query Arn --output text) || die "not signed in to AWS"
[[ $who == */pog.tofu ]] || die "signed in as $who, but this must run as pog.tofu"
echo "Signed in as $who"

use_local_state() {
  printf 'terraform {\n  backend "local" {}\n}\n' >backend_override.tf
  tofu init -input=false "$@"
}

use_bucket_state() {
  rm -f backend_override.tf
  tofu init -input=false -backend-config="bucket=$bucket" -backend-config="region=$AWS_REGION" "$@"
}

# State on this computer means an earlier run stopped halfway.
has_local_state() { [ -s terraform.tfstate ] && [ "$(jq '.resources | length' terraform.tfstate)" -gt 0 ]; }

bucket=$(state_bucket)

if [ "$action" = up ]; then
  if has_local_state || [ -z "$bucket" ]; then
    use_local_state -reconfigure
    tofu apply ${approve[@]+"${approve[@]}"}
    bucket=$(tofu output -raw state_bucket)
    use_bucket_state -migrate-state -force-copy
    rm -f terraform.tfstate terraform.tfstate.backup
  else
    aws s3api head-object --bucket "$bucket" --key bootstrap/terraform.tfstate >/dev/null 2>&1 ||
      die "$bucket has no bootstrap state. Finish the interrupted run in the shell where it started"
    use_bucket_state -reconfigure
    tofu apply ${approve[@]+"${approve[@]}"}
  fi
  tofu plan -input=false -detailed-exitcode >/dev/null || die "OpenTofu still sees changes to make; run this again"
  echo "Done. State is in s3://$bucket"
else
  if ! has_local_state; then
    [ -n "$bucket" ] || die "there is no state bucket, so nothing to remove"
    platform=$(aws s3api list-objects-v2 --bucket "$bucket" --prefix platform/terraform.tfstate --query 'Contents[].Key' --output text)
    if [[ $platform == *platform/terraform.tfstate* ]]; then
      left=$(aws s3 cp "s3://$bucket/platform/terraform.tfstate" - | jq '[.resources[] | select(.mode == "managed")] | length')
      [ "$left" -eq 0 ] || die "the platform still has $left resources. Destroy it first: docs/operations.md, Tearing down"
    fi
    use_bucket_state -reconfigure
    use_local_state -migrate-state -force-copy
  else
    use_local_state -reconfigure
  fi
  echo "This deletes the state bucket and everything in it, including config/platform.tfvars."
  # The bucket refuses deletion while it holds objects, unless this is set first.
  tofu apply -var allow_destroy=true ${approve[@]+"${approve[@]}"}
  tofu destroy -var allow_destroy=true ${approve[@]+"${approve[@]}"}
  rm -f terraform.tfstate terraform.tfstate.backup backend_override.tf
  echo "Done. The bootstrap resources are gone."
fi
