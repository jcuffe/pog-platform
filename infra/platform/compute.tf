# The single k3s node runs in an auto-scaling group of exactly one instance.
# The ASG does not add capacity. It is a self-healing mechanism: when the
# instance disappears (Spot interruption, hardware failure, instance refresh),
# a new one launches, re-claims the Elastic IP and re-attaches the data volume.

data "aws_ssm_parameter" "ubuntu_ami" {
  count = var.ami_id == null ? 1 : 0
  name  = "/aws/service/canonical/ubuntu/server/${var.ubuntu_release}/stable/current/${var.architecture}/hvm/ebs-gp3/ami-id"
}

locals {
  ami_id = coalesce(var.ami_id, try(data.aws_ssm_parameter.ubuntu_ami[0].insecure_value, null))

  user_data = templatefile("${path.module}/templates/user-data.sh.tftpl", {
    name                   = var.name
    region                 = var.region
    public_ip              = aws_eip.node.public_ip
    eip_allocation_id      = aws_eip.node.allocation_id
    data_volume_id         = aws_ebs_volume.data.id
    data_volume_serial     = replace(aws_ebs_volume.data.id, "-", "")
    k3s_version            = var.k3s_version
    domain                 = var.domain
    acme_email             = var.acme_email
    git_repository_url     = var.git_repository_url
    git_branch             = var.git_branch
    cluster_path           = "clusters/${var.name}"
    ssm_param_sops_age_key = local.ssm_param_sops_age_key
    ssm_param_kubeconfig   = local.ssm_param_kubeconfig
  })

  node_tags = merge(var.tags, {
    Name      = "${var.name}-node"
    Project   = var.name
    Stack     = "platform"
    ManagedBy = "opentofu"
  })
}

# The stable public address of the platform. DNS points here; the node
# associates it to itself at boot.
resource "aws_eip" "node" {
  domain = "vpc"

  tags = { Name = "${var.name}-node" }

  depends_on = [aws_internet_gateway.this]
}

resource "aws_launch_template" "node" {
  name                   = "${var.name}-node"
  description            = "k3s single-node cluster (${var.k3s_version})"
  image_id               = local.ami_id
  update_default_version = true
  user_data              = base64encode(local.user_data)
  vpc_security_group_ids = [aws_security_group.node.id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.node.arn
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required" # IMDSv2 only
    # Hop limit 1: the host can reach instance metadata (and so the node's IAM
    # role), but pods, which sit one network hop further away, cannot.
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  block_device_mappings {
    device_name = "/dev/sda1" # Ubuntu's root device

    ebs {
      volume_size           = var.root_volume_size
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

  monitoring {
    enabled = false # Detailed monitoring costs extra; basic 5-minute metrics are free.
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.node_tags
  }

  tag_specifications {
    resource_type = "volume"
    tags          = merge(local.node_tags, { Name = "${var.name}-node-root" })
  }

  tags = { Name = "${var.name}-node" }
}

resource "aws_autoscaling_group" "node" {
  name                      = "${var.name}-node"
  min_size                  = 1
  max_size                  = 1
  desired_capacity          = 1
  vpc_zone_identifier       = [aws_subnet.public.id]
  health_check_type         = "EC2"
  health_check_grace_period = 300
  capacity_rebalance        = false # The data volume can attach to only one instance at a time.

  mixed_instances_policy {
    instances_distribution {
      on_demand_base_capacity                  = 0
      on_demand_percentage_above_base_capacity = var.use_spot ? 0 : 100
      on_demand_allocation_strategy            = "prioritized"
      spot_allocation_strategy                 = "price-capacity-optimized"
    }

    launch_template {
      launch_template_specification {
        launch_template_id = aws_launch_template.node.id
        version            = aws_launch_template.node.latest_version
      }

      dynamic "override" {
        for_each = var.instance_types

        content {
          instance_type = override.value
        }
      }
    }
  }

  # Any launch template change (user data, AMI, k3s version) replaces the node.
  # Minimum healthy 0% means terminate first, then launch: the data volume and
  # Elastic IP must be released before the new node can claim them. Expect a
  # few minutes of downtime per change.
  instance_refresh {
    strategy = "Rolling"

    preferences {
      min_healthy_percentage = 0
      max_healthy_percentage = 100
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.name}-node"
    propagate_at_launch = false # The launch template tags the instance.
  }

  tag {
    key                 = "Project"
    value               = var.name
    propagate_at_launch = false
  }

  # The node's boot script needs its permissions and a route to the internet
  # before it starts.
  depends_on = [
    aws_iam_role_policy.node,
    aws_iam_role_policy_attachment.node_ssm,
    aws_route_table_association.public,
  ]
}
