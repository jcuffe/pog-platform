# Worker nodes: a managed node group, one small Spot instance per zone. EKS
# creates, drains and replaces the instances.

resource "aws_launch_template" "node" {
  name                   = "${var.name}-node"
  description            = "EKS worker nodes"
  update_default_version = true

  # No image, instance type, IAM profile or security group here: EKS supplies
  # them, including the cluster security group.

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
    # Hop limit 1: the host can reach instance metadata (and so the node's IAM
    # role), but pods, which sit one network hop further away, cannot.
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda" # Amazon Linux's root device

    ebs {
      volume_size           = var.node_volume_size
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  dynamic "credit_specification" {
    for_each = var.cpu_credits == null ? [] : [var.cpu_credits]

    content {
      cpu_credits = credit_specification.value
    }
  }

  # No tag_specifications: with them, whoever starts a node update (here, the
  # patch schedule) also needs ec2:RunInstances and ec2:CreateTags:
  # https://docs.aws.amazon.com/eks/latest/userguide/launch-templates.html
}

resource "aws_eks_node_group" "this" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.name}-nodes"
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [for s in aws_subnet.public : s.id]
  version         = aws_eks_cluster.this.version

  ami_type       = var.architecture == "arm64" ? "AL2023_ARM_64_STANDARD" : "AL2023_x86_64_STANDARD"
  capacity_type  = var.use_spot ? "SPOT" : "ON_DEMAND"
  instance_types = var.instance_types

  scaling_config {
    min_size     = var.node_count
    max_size     = var.node_count
    desired_size = var.node_count
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

  # DEFAULT adds new nodes before removing old ones, so updates briefly need
  # spare EC2 quota. MINIMAL removes first and never exceeds node_count.
  update_config {
    max_unavailable = 1
    update_strategy = var.node_update_strategy
  }

  lifecycle {
    # The weekly patch schedule moves nodes to newer images outside OpenTofu.
    ignore_changes = [release_version]
  }

  depends_on = [
    aws_iam_role_policy_attachment.node,
    aws_iam_service_linked_role.spot,
    aws_eks_addon.before_nodes,
  ]
}

# EC2 creates this role by itself only for Spot requests made in the console:
# https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/service-linked-roles-spot-instance-requests.html
resource "aws_iam_service_linked_role" "spot" {
  count = var.use_spot && var.create_spot_service_linked_role ? 1 : 0

  aws_service_name = "spot.amazonaws.com"
}

# ---------------------------------------------------------------------------
# Weekly node patching. With no version in the request, EKS moves the group to
# the newest image for its current Kubernetes version:
# https://docs.aws.amazon.com/eks/latest/APIReference/API_UpdateNodegroupVersion.html
# ---------------------------------------------------------------------------

resource "aws_scheduler_schedule" "node_patching" {
  name                         = "${var.name}-node-patching"
  description                  = "Move the EKS nodes to the latest patched image"
  schedule_expression          = var.node_patch_schedule
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "${local.arn_prefix}:scheduler:::aws-sdk:eks:updateNodegroupVersion"
    role_arn = aws_iam_role.node_patching.arn

    input = jsonencode({
      ClusterName   = aws_eks_cluster.this.name
      NodegroupName = aws_eks_node_group.this.node_group_name
    })

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}
