# shellcheck shell=bash disable=SC2034 # variables here are used by the scripts that source this file
# Shared helpers for the operator scripts. Source it; don't execute it.
#
# Configuration (environment variables):
#   POG_NAME    platform name, i.e. the OpenTofu `name` variable (default: pog)
#   AWS_REGION  region the platform runs in (default: AWS CLI configuration)
#   AWS_PROFILE credentials to use, as usual for the AWS CLI

POG_NAME=${POG_NAME:-pog}
POG_KUBECONFIG=${POG_KUBECONFIG:-$HOME/.kube/$POG_NAME.yaml}
POG_PARAM_SOPS_AGE_KEY="/$POG_NAME/flux/sops-age-key"

die() {
  echo "error: $*" >&2
  exit 1
}

need() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null || die "'$cmd' is required but not installed"
  done
}

# Prints the name of the state bucket, or nothing if there is none. Its ending
# is generated, so look it up among this account's buckets.
state_bucket() {
  local names
  names=$(aws s3api list-buckets --prefix "$POG_NAME-tfstate-" --query 'Buckets[].Name' --output text) || die "could not list S3 buckets"
  [ "$names" != None ] || names=
  [ "$(wc -w <<<"$names")" -le 1 ] || die "found several state buckets: $names"
  echo "$names"
}
