# Worker nodes: two managed node groups, together three small instances.
# EKS creates, drains and replaces the instances.
#   on_demand  1 node that AWS can't reclaim, covered by the t4g.small free trial
#   spot       2 cheaper nodes that AWS can reclaim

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

locals {
  node_ami_type = var.architecture == "arm64" ? "AL2023_ARM_64_STANDARD" : "AL2023_x86_64_STANDARD"

  node_group_names = {
    on_demand = "${var.name}-on-demand"
    spot      = "${var.name}-spot"
  }

  # Each group balances only its own nodes across zones, so give the groups
  # different zones where there are enough: On-Demand gets the first ones and
  # Spot the rest. With two zones, Spot uses both. A Spot shortage in one zone
  # then can't take out every Spot node.
  on_demand_zone_count = min(var.on_demand_node_count, length(local.availability_zones))
  on_demand_zones      = slice(local.availability_zones, 0, local.on_demand_zone_count)
  remaining_zones      = slice(local.availability_zones, local.on_demand_zone_count, length(local.availability_zones))
  spot_zones           = length(local.remaining_zones) >= min(2, max(1, var.spot_node_count)) ? local.remaining_zones : local.availability_zones

  node_groups = merge(
    { for group in aws_eks_node_group.on_demand : "on_demand" => group },
    { for group in aws_eks_node_group.spot : "spot" => group },
  )
}

resource "aws_eks_node_group" "on_demand" {
  count = var.on_demand_node_count > 0 ? 1 : 0

  cluster_name    = aws_eks_cluster.this.name
  node_group_name = local.node_group_names.on_demand
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [for zone in local.on_demand_zones : aws_subnet.public[zone].id]
  version         = aws_eks_cluster.this.version

  ami_type       = local.node_ami_type
  capacity_type  = "ON_DEMAND"
  instance_types = var.instance_types

  scaling_config {
    min_size     = var.on_demand_node_count
    max_size     = var.on_demand_node_count
    desired_size = var.on_demand_node_count
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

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
    aws_eks_addon.before_nodes,
  ]
}

resource "aws_eks_node_group" "spot" {
  count = var.spot_node_count > 0 ? 1 : 0

  cluster_name    = aws_eks_cluster.this.name
  node_group_name = local.node_group_names.spot
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = [for zone in local.spot_zones : aws_subnet.public[zone].id]
  version         = aws_eks_cluster.this.version

  ami_type       = local.node_ami_type
  capacity_type  = "SPOT"
  instance_types = var.instance_types

  scaling_config {
    min_size     = var.spot_node_count
    max_size     = var.spot_node_count
    desired_size = var.spot_node_count
  }

  launch_template {
    id      = aws_launch_template.node.id
    version = aws_launch_template.node.latest_version
  }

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
    aws_eks_addon.before_nodes,
    aws_iam_service_linked_role.spot,
    # Update the groups one after the other, never both at once.
    aws_eks_node_group.on_demand,
  ]
}

# EC2 creates this role by itself only for Spot requests made in the console:
# https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/service-linked-roles-spot-instance-requests.html
resource "aws_iam_service_linked_role" "spot" {
  count = var.spot_node_count > 0 && var.create_spot_service_linked_role ? 1 : 0

  aws_service_name = "spot.amazonaws.com"
}

# ---------------------------------------------------------------------------
# Weekly node patching, on a different day for each group. With no version in the
# request, EKS moves the group to the newest image for its current Kubernetes version:
# https://docs.aws.amazon.com/eks/latest/APIReference/API_UpdateNodegroupVersion.html
# ---------------------------------------------------------------------------

resource "aws_scheduler_schedule" "node_patching" {
  for_each = local.node_groups

  name                         = "${local.node_group_names[each.key]}-patching"
  description                  = "Move the ${local.node_group_names[each.key]} nodes to the latest patched image"
  schedule_expression          = var.node_patch_schedules[each.key]
  schedule_expression_timezone = "UTC"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "${local.arn_prefix}:scheduler:::aws-sdk:eks:updateNodegroupVersion"
    role_arn = aws_iam_role.node_patching.arn

    input = jsonencode({
      ClusterName   = aws_eks_cluster.this.name
      NodegroupName = each.value.node_group_name
    })

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}
