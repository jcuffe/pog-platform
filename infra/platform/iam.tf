data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

locals {
  arn_prefix         = "arn:${data.aws_partition.current.partition}"
  account_id         = data.aws_caller_identity.current.account_id
  managed_policy_arn = "${local.arn_prefix}:iam::aws:policy"
}

data "aws_iam_policy_document" "assume" {
  for_each = {
    cluster   = "eks.amazonaws.com"
    node      = "ec2.amazonaws.com"
    scheduler = "scheduler.amazonaws.com"
  }

  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = [each.value]
    }
  }
}

# ---------------------------------------------------------------------------
# Cluster role: lets the EKS control plane manage its own AWS resources
# ---------------------------------------------------------------------------

resource "aws_iam_role" "cluster" {
  name               = "${var.name}-cluster"
  assume_role_policy = data.aws_iam_policy_document.assume["cluster"].json
}

resource "aws_iam_role_policy_attachment" "cluster" {
  role       = aws_iam_role.cluster.name
  policy_arn = "${local.managed_policy_arn}/AmazonEKSClusterPolicy"
}

# ---------------------------------------------------------------------------
# Node role. Ordinary pods cannot use it: the metadata hop limit is 1 (see
# nodes.tf). Host-network pods can, which is how the VPC CNI gets its
# permissions.
# ---------------------------------------------------------------------------

resource "aws_iam_role" "node" {
  name               = "${var.name}-node"
  assume_role_policy = data.aws_iam_policy_document.assume["node"].json
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEC2ContainerRegistryPullOnly",
    "AmazonEKS_CNI_Policy",
  ])

  role       = aws_iam_role.node.name
  policy_arn = "${local.managed_policy_arn}/${each.value}"
}

# ---------------------------------------------------------------------------
# Node patching role: may start an update of these node groups
# ---------------------------------------------------------------------------

resource "aws_iam_role" "node_patching" {
  name               = "${var.name}-node-patching"
  assume_role_policy = data.aws_iam_policy_document.assume["scheduler"].json
}

data "aws_iam_policy_document" "node_patching" {
  statement {
    actions   = ["eks:UpdateNodegroupVersion"]
    resources = [for group in local.node_group_names : "${local.arn_prefix}:eks:${var.region}:${local.account_id}:nodegroup/${var.name}/${group}/*"]
  }
}

resource "aws_iam_role_policy" "node_patching" {
  name   = "${var.name}-node-patching"
  role   = aws_iam_role.node_patching.id
  policy = data.aws_iam_policy_document.node_patching.json
}
