#!/usr/bin/env bash
# The steps of .github/workflows/infrastructure.yaml. Not meant to be run by hand.
#
# The workflow's logs are public, so OpenTofu's output goes to the private state
# bucket, under runs/<stack>/<run id>/, and only a summary is printed.
#
# Usage: scripts/ci-tofu.sh select|plan|apply
set -euo pipefail
cd "$(dirname "$0")/.."

# Prints the stack to run: the requested one, or the one this push changed.
select_stack() {
  local changed stacks
  if [ -n "${REQUESTED:-}" ]; then
    stacks=$REQUESTED
  else
    changed=$(git diff --name-only "$BEFORE" HEAD -- infra)
    stacks=$(sed -nE 's#^infra/(bootstrap|platform)/.*#\1#p' <<<"$changed" | sort -u)
  fi
  if [ "$(wc -w <<<"$stacks")" -gt 1 ]; then
    echo "::warning::Both stacks changed. Running bootstrap; start platform by hand afterwards."
    stacks=bootstrap
  fi
  echo "Stack: ${stacks:-none}"
  echo "stack=$stacks" >>"$GITHUB_OUTPUT"
}

# Runs a command with its output in a file that finish() uploads.
quietly() { "$@" >>"$work/$mode.txt" 2>&1; }

finish() {
  local status=$?
  aws s3 cp --only-show-errors "$work/$mode.txt" "$run/$mode.txt" || true
  rm -rf "$work"
  [ "$status" -eq 0 ] || echo "::error::$mode failed. Details: runs/$STACK/$GITHUB_RUN_ID/$mode.txt in the state bucket."
  exit "$status"
}

mode=${1:-}
if [ "$mode" = select ]; then
  select_stack
  exit
fi
case $mode in plan | apply) ;; *) echo "usage: $0 select|plan|apply" >&2; exit 2 ;; esac
case ${STACK:-} in bootstrap | platform) ;; *) echo "unknown stack" >&2; exit 2 ;; esac
[ -n "${AWS_ACCOUNT_ID:-}" ] || { echo "::error::The production environment has no AWS_ACCOUNT_ID secret." >&2; exit 1; }

bucket=pog-tfstate-$AWS_ACCOUNT_ID-us-east-1
run=s3://$bucket/runs/$STACK/$GITHUB_RUN_ID
work=$(mktemp -d)
: >"$work/$mode.txt"
trap finish EXIT
tofu=(tofu "-chdir=infra/$STACK")
export TF_IN_AUTOMATION=1 TF_INPUT=0

quietly "${tofu[@]}" init -no-color -lockfile=readonly -backend-config="bucket=$bucket" -backend-config="region=us-east-1"

if [ "$mode" = plan ]; then
  args=()
  if [ "$STACK" = platform ]; then
    # Holds an email address, so it lives in the bucket and not in this repository.
    quietly aws s3 cp "s3://$bucket/config/platform.tfvars" "$work/platform.tfvars"
    args+=("-var-file=$work/platform.tfvars")
  fi
  code=0
  quietly "${tofu[@]}" plan -no-color -detailed-exitcode -out="$work/tfplan" "${args[@]}" || code=$?
  case $code in
    0) echo "No changes."; echo "changes=false" >>"$GITHUB_OUTPUT" ;;
    2)
      quietly aws s3 cp "$work/tfplan" "$run/tfplan"
      grep -E '^Plan: ' "$work/plan.txt" | tee -a "$GITHUB_STEP_SUMMARY"
      echo "Read the full plan before approving apply: runs/$STACK/$GITHUB_RUN_ID/plan.txt in the state bucket."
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
