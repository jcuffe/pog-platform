# Offline tests: `tofu test` from infra/platform. The AWS provider is mocked,
# so no credentials are needed and nothing is created. They pin the
# properties this design depends on.

mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_resource "aws_eip" {
    defaults = {
      public_ip     = "203.0.113.10"
      allocation_id = "eipalloc-0123456789abcdef0"
    }
  }
  mock_resource "aws_ebs_volume" {
    defaults = {
      id  = "vol-0123456789abcdef0"
      arn = "arn:aws:ec2:us-east-1:123456789012:volume/vol-0123456789abcdef0"
    }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::123456789012:instance-profile/mock" }
  }
  mock_resource "aws_launch_template" {
    defaults = { latest_version = 1 }
  }
}

variables {
  domain     = "example.com"
  acme_email = "ops@example.com"
}

run "secure_defaults" {
  command = plan

  assert {
    condition     = toset(keys(aws_vpc_security_group_ingress_rule.node_http)) == toset(["80", "443"])
    error_message = "Only ports 80 and 443 may be open to the internet (SSH and the API go through SSM)."
  }

  assert {
    condition     = aws_launch_template.node.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 must be enforced."
  }

  assert {
    condition     = aws_launch_template.node.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "IMDS hop limit must be 1 so pods cannot obtain the node's IAM credentials."
  }

  assert {
    condition     = aws_ebs_volume.data.encrypted && aws_launch_template.node.block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "Root and data volumes must be encrypted."
  }

  assert {
    condition     = aws_ebs_volume.data.availability_zone == aws_subnet.public.availability_zone
    error_message = "The data volume must be in the node's availability zone."
  }

  assert {
    condition     = aws_autoscaling_group.node.max_size == 1 && aws_autoscaling_group.node.instance_refresh[0].preferences[0].min_healthy_percentage == 0
    error_message = "Exactly one node, replaced terminate-first (the data volume attaches to one instance at a time)."
  }

  assert {
    condition     = aws_autoscaling_group.node.mixed_instances_policy[0].instances_distribution[0].on_demand_percentage_above_base_capacity == 0
    error_message = "Spot should be the default."
  }

  assert {
    condition     = length(aws_budgets_budget.monthly) == 0
    error_message = "No budget should be created without an alert email."
  }
}

run "user_data_wires_node_to_its_resources" {
  command = plan

  assert {
    condition     = strcontains(local.user_data, "EIP_ALLOCATION_ID='eipalloc-0123456789abcdef0'")
    error_message = "User data must reference the Elastic IP allocation."
  }

  assert {
    condition     = strcontains(local.user_data, "nvme-Amazon_Elastic_Block_Store_vol0123456789abcdef0'")
    error_message = "User data must locate the data volume by its NVMe serial (volume ID without the dash)."
  }

  assert {
    condition     = strcontains(local.user_data, "CLUSTER_PATH='clusters/pog'")
    error_message = "User data must bootstrap Flux from clusters/<name>."
  }

  assert {
    condition     = strcontains(local.user_data, "DOMAIN='example.com'")
    error_message = "User data must pass the domain to the cluster-vars ConfigMap."
  }

  assert {
    condition     = length(local.user_data) < 16384
    error_message = "EC2 user data is limited to 16 KiB."
  }
}

run "on_demand_and_budget" {
  command = plan

  variables {
    use_spot           = false
    budget_alert_email = "ops@example.com"
  }

  assert {
    condition     = aws_autoscaling_group.node.mixed_instances_policy[0].instances_distribution[0].on_demand_percentage_above_base_capacity == 100
    error_message = "use_spot = false must launch On-Demand capacity."
  }

  assert {
    condition     = length(aws_budgets_budget.monthly) == 1
    error_message = "A budget should be created when an alert email is set."
  }
}

run "pinned_ami_skips_lookup" {
  command = plan

  variables {
    ami_id = "ami-0fedcba9876543210"
  }

  assert {
    condition     = aws_launch_template.node.image_id == "ami-0fedcba9876543210" && length(data.aws_ssm_parameter.ubuntu_ami) == 0
    error_message = "A pinned ami_id must be used as-is."
  }
}
