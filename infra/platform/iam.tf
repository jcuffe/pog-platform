data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  arn_prefix = "arn:${data.aws_partition.current.partition}"
  account_id = data.aws_caller_identity.current.account_id

  # SSM parameters exchanged between the operator and the node. OpenTofu does
  # not manage their values, so secrets never land in OpenTofu state:
  #  - sops_age_key: written by scripts/sops-init.sh, read by the node at boot
  #  - kubeconfig:   written by the node at boot, read by scripts/kubeconfig.sh
  ssm_param_sops_age_key = "/${var.name}/flux/sops-age-key"
  ssm_param_kubeconfig   = "/${var.name}/k3s/kubeconfig"

  ssm_param_arn_prefix = "${local.arn_prefix}:ssm:${var.region}:${local.account_id}:parameter"
}

# ---------------------------------------------------------------------------
# Node role
#
# Only the host's boot script uses these credentials. Pods cannot reach them:
# the instance metadata hop limit is 1 (see compute.tf).
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "node_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "${var.name}-node"
  assume_role_policy = data.aws_iam_policy_document.node_assume.json
}

# Session Manager: shell and port-forwarding with no inbound ports or SSH keys.
resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "${local.arn_prefix}:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "node" {
  statement {
    sid       = "Describe"
    actions   = ["ec2:DescribeVolumes", "ec2:DescribeAddresses"]
    resources = ["*"]
  }

  statement {
    sid     = "ClaimElasticIp"
    actions = ["ec2:AssociateAddress", "ec2:DisassociateAddress"] # re-association takes it from the previous node
    resources = [
      "${local.arn_prefix}:ec2:${var.region}:${local.account_id}:elastic-ip/${aws_eip.node.allocation_id}",
      "${local.arn_prefix}:ec2:${var.region}:${local.account_id}:instance/*",
      "${local.arn_prefix}:ec2:${var.region}:${local.account_id}:network-interface/*",
    ]
  }

  statement {
    sid     = "AttachDataVolume"
    actions = ["ec2:AttachVolume"]
    resources = [
      aws_ebs_volume.data.arn,
      "${local.arn_prefix}:ec2:${var.region}:${local.account_id}:instance/*",
    ]
  }

  statement {
    sid       = "ReadSopsAgeKey"
    actions   = ["ssm:GetParameter"]
    resources = ["${local.ssm_param_arn_prefix}${local.ssm_param_sops_age_key}"]
  }

  statement {
    sid       = "PublishKubeconfig"
    actions   = ["ssm:PutParameter"]
    resources = ["${local.ssm_param_arn_prefix}${local.ssm_param_kubeconfig}"]
  }
}

resource "aws_iam_role_policy" "node" {
  name   = "${var.name}-node"
  role   = aws_iam_role.node.id
  policy = data.aws_iam_policy_document.node.json
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.name}-node"
  role = aws_iam_role.node.name
}

# ---------------------------------------------------------------------------
# Data Lifecycle Manager role (daily data-volume snapshots)
# ---------------------------------------------------------------------------

data "aws_iam_policy_document" "dlm_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["dlm.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "dlm" {
  name               = "${var.name}-dlm"
  assume_role_policy = data.aws_iam_policy_document.dlm_assume.json
}

resource "aws_iam_role_policy_attachment" "dlm" {
  role       = aws_iam_role.dlm.name
  policy_arn = "${local.arn_prefix}:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole"
}
