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
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{}" }
  }
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b", "us-east-1c", "us-east-1d"] }
  }
  mock_data "aws_ec2_instance_type_offerings" {
    defaults = { locations = ["us-east-1a", "us-east-1c", "us-east-1d", "us-east-1e"] }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::123456789012:role/mock" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eks_node_group" {
    defaults = {
      resources = [{ autoscaling_groups = [{ name = "eks-pog-nodes" }], remote_access_security_group_id = "" }]
    }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/mock/0123456789abcdef" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/mock/0123456789abcdef" }
  }
}

variables {
  domain            = "example.com"
  acme_email        = "ops@example.com"
  api_allowed_cidrs = ["203.0.113.4/32"]
}

run "secure_defaults" {
  command = plan

  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.load_balancer : r.from_port]) == toset([80, 443])
    error_message = "Only ports 80 and 443 may be open to the internet."
  }

  assert {
    condition     = alltrue([for r in aws_vpc_security_group_ingress_rule.nodes_from_load_balancer : r.cidr_ipv4 == null])
    error_message = "Nodes have public IPs, so they must accept traffic only from the load balancer's security group."
  }

  assert {
    condition     = aws_eks_cluster.this.vpc_config[0].public_access_cidrs == toset(["203.0.113.4/32"])
    error_message = "The public API endpoint must be limited to api_allowed_cidrs."
  }

  assert {
    condition     = aws_launch_template.node.metadata_options[0].http_tokens == "required" && aws_launch_template.node.metadata_options[0].http_put_response_hop_limit == 1
    error_message = "IMDSv2 with hop limit 1 is required, so pods cannot obtain the node's IAM credentials."
  }

  assert {
    condition     = aws_launch_template.node.block_device_mappings[0].ebs[0].encrypted == "true"
    error_message = "Node volumes must be encrypted."
  }

  assert {
    condition     = jsondecode(aws_eks_addon.before_nodes["vpc-cni"].configuration_values).enableNetworkPolicy == "true"
    error_message = "NetworkPolicy enforcement must be on."
  }
}

run "cost_defaults" {
  command = plan

  assert {
    condition     = aws_eks_cluster.this.upgrade_policy[0].support_type == "STANDARD"
    error_message = "The cluster must never drift into paid extended support."
  }

  assert {
    condition     = aws_eks_node_group.this.capacity_type == "SPOT" && tolist(aws_eks_node_group.this.instance_types) == tolist(["t4g.small"]) && aws_eks_node_group.this.scaling_config[0].max_size == 3
    error_message = "The default is three t4g.small Spot nodes."
  }

  assert {
    condition     = aws_launch_template.node.credit_specification[0].cpu_credits == "standard"
    error_message = "T4g instances default to unlimited credits, which can bill surplus charges."
  }

  assert {
    condition     = length(aws_budgets_budget.monthly) == 0
    error_message = "No budget should be created without an alert email."
  }
}

run "high_availability" {
  command = plan

  assert {
    condition     = local.availability_zones == tolist(["us-east-1a", "us-east-1c", "us-east-1d"])
    error_message = "Nodes must span three zones that support both EKS and the instance type."
  }

  assert {
    condition     = length(distinct([for s in aws_subnet.public : s.cidr_block])) == 3
    error_message = "Each zone needs its own subnet range."
  }

  assert {
    condition     = aws_lb.ingress.enable_cross_zone_load_balancing
    error_message = "Traffic must reach healthy nodes in other zones while a node is replaced."
  }
}

run "ingress_works_from_inside_the_cluster" {
  command = plan

  assert {
    condition     = alltrue([for t in aws_lb_target_group.ingress : t.preserve_client_ip == "false" && t.proxy_protocol_v2])
    error_message = "Client IP preservation breaks node-to-self connections (cert-manager's self-check); use the proxy protocol."
  }
}

run "node_patching_targets_the_node_group" {
  command = plan

  assert {
    condition     = jsondecode(aws_scheduler_schedule.node_patching.target[0].input) == { ClusterName = "pog", NodegroupName = "pog-nodes" }
    error_message = "The patch schedule must update this cluster's node group."
  }

  assert {
    condition     = aws_scheduler_schedule.node_patching.target[0].arn == "arn:aws:scheduler:::aws-sdk:eks:updateNodegroupVersion"
    error_message = "The patch schedule must call eks:UpdateNodegroupVersion."
  }
}

run "on_demand_and_budget" {
  command = plan

  variables {
    use_spot           = false
    budget_alert_email = "ops@example.com"
  }

  assert {
    condition     = aws_eks_node_group.this.capacity_type == "ON_DEMAND" && length(aws_iam_service_linked_role.spot) == 0
    error_message = "use_spot = false must launch On-Demand capacity and skip the Spot role."
  }

  assert {
    condition     = length(aws_budgets_budget.monthly) == 1
    error_message = "A budget should be created when an alert email is set."
  }
}

run "api_cidrs_cannot_be_empty" {
  command = plan

  variables {
    api_allowed_cidrs = []
  }

  expect_failures = [var.api_allowed_cidrs]
}
