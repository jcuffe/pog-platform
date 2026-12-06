# shellcheck shell=bash disable=SC2034 # variables here are used by the scripts that source this file
# Shared helpers for the operator scripts. Source it; don't execute it.
#
# Configuration (environment variables):
#   POG_NAME    platform name, i.e. the OpenTofu `name` variable (default: pog)
#   AWS_REGION  region the platform runs in (default: AWS CLI configuration)
#   AWS_PROFILE credentials to use, as usual for the AWS CLI

POG_NAME=${POG_NAME:-pog}
POG_ASG="$POG_NAME-node"
POG_PARAM_KUBECONFIG="/$POG_NAME/k3s/kubeconfig"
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

# Prints the instance ID of the node currently in service.
node_instance_id() {
  local id
  # shellcheck disable=SC2016 # backticks are JMESPath literals, not shell
  id=$(aws autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$POG_ASG" \
    --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId | [0]' \
    --output text)
  [ -n "$id" ] && [ "$id" != "None" ] || die "no in-service instance in auto-scaling group $POG_ASG"
  echo "$id"
}
