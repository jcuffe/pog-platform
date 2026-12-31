#!/usr/bin/env bash
# The steps of .github/workflows/infrastructure.yaml. Not meant to be run by hand.
#
# The workflow's logs are public, so OpenTofu's output goes to the private state
# bucket, under runs/<run id>/, and only a summary is printed.
#
# Usage: scripts/ci-tofu.sh plan|apply      (DESTROY=true plans a full teardown)
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/lib.sh
source scripts/lib.sh

mode=${1:-}
[[ $mode == plan || $mode == apply ]] || die "usage: $0 plan|apply"
bucket=$(state_bucket)
[ -n "$bucket" ] || die "no state bucket in this account; deploy the foundation first: docs/aws-account.md"
run=s3://$bucket/runs/$GITHUB_RUN_ID
work=$(mktemp -d)
: >"$work/$mode.txt"

# Runs a command with its output in a file that finish() uploads.
quietly() { "$@" >>"$work/$mode.txt" 2>&1; }

finish() {
  local status=$?
  aws s3 cp --only-show-errors "$work/$mode.txt" "$run/$mode.txt" || true
  rm -rf "$work"
  [ "$status" -eq 0 ] || echo "::error::$mode failed. Details: runs/$GITHUB_RUN_ID/$mode.txt in the state bucket."
  exit "$status"
}
trap finish EXIT

tofu=(tofu -chdir=infra/platform)
export TF_IN_AUTOMATION=1 TF_INPUT=0
quietly "${tofu[@]}" init -no-color -lockfile=readonly -backend-config="bucket=$bucket" -backend-config="region=$AWS_REGION"

if [ "$mode" = plan ]; then
  # Holds an email address, so it lives in the bucket and not in this repository.
  quietly aws s3 cp "s3://$bucket/config/platform.tfvars" "$work/platform.tfvars"
  args=("-var-file=$work/platform.tfvars")
  if [ "${DESTROY:-}" = true ]; then
    args+=(-destroy)
    echo "::warning::This plan destroys the whole platform."
  fi
  code=0
  quietly "${tofu[@]}" plan -no-color -detailed-exitcode -out="$work/tfplan" "${args[@]}" || code=$?
  case $code in
    0) echo "No changes."; echo "changes=false" >>"$GITHUB_OUTPUT" ;;
    2)
      quietly aws s3 cp "$work/tfplan" "$run/tfplan"
      grep -E '^Plan: ' "$work/plan.txt" | tee -a "$GITHUB_STEP_SUMMARY"
      echo "Read the full plan before approving apply: runs/$GITHUB_RUN_ID/plan.txt in the state bucket."
      echo "changes=true" >>"$GITHUB_OUTPUT"
      ;;
    *) exit "$code" ;;
  esac
else
  # Applies exactly the plan that was reviewed. OpenTofu refuses it if the state
  # has changed since.
  quietly aws s3 cp "$run/tfplan" "$work/tfplan"
  quietly "${tofu[@]}" apply -no-color "$work/tfplan"
  grep -E '^Apply complete!' "$work/apply.txt" | tee -a "$GITHUB_STEP_SUMMARY"
fi
