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
    defaults = { names = ["us-west-1a", "us-west-1b", "us-west-1c"] }
  }
  mock_data "aws_ec2_instance_type_offerings" {
    defaults = { locations = ["us-west-1a", "us-west-1c", "us-west-1d"] }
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
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-1:123456789012:loadbalancer/net/mock/0123456789abcdef" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-1:123456789012:targetgroup/mock/0123456789abcdef" }
  }
}

# Tests also load terraform.tfvars, so undo what it sets.
variables {
  account_id         = "123456789012"
  domain             = "example.com"
  acme_email         = "ops@example.com"
  budget_alert_email = null
  availability_zones = null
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
    condition     = aws_eks_cluster.this.access_config[0].authentication_mode == "API" && !aws_eks_cluster.this.access_config[0].bootstrap_cluster_creator_admin_permissions
    error_message = "The API is on the internet, so only explicit access entries may grant access to it."
  }

  assert {
    condition = { for k, e in aws_eks_access_entry.admin : k => e.principal_arn } == {
      github-actions = "arn:aws:iam::123456789012:role/pog-github-actions"
      "pog.admin"    = "arn:aws:iam::123456789012:user/pog.admin"
    } && keys(aws_eks_access_policy_association.admin) == keys(aws_eks_access_entry.admin)
    error_message = "Only GitHub Actions and pog.admin may administer the cluster."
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
    condition     = { for k, g in local.node_groups : k => [g.capacity_type, g.scaling_config[0].max_size, join(",", g.instance_types)] } == { on_demand = ["ON_DEMAND", 1, "t4g.small"], spot = ["SPOT", 2, "t4g.small"] }
    error_message = "The default is one On-Demand t4g.small (free trial) and two on Spot."
  }

  assert {
    condition     = alltrue([for g in local.node_groups : g.update_config[0].update_strategy == "MINIMAL"])
    error_message = "Updates must fit in the default quota of 5 vCPUs each for On-Demand and Spot."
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
    condition     = local.availability_zones == tolist(["us-west-1a", "us-west-1c"])
    error_message = "Nodes must span every zone, up to three, that supports both EKS and the instance type."
  }

  assert {
    condition     = length(distinct([for s in aws_subnet.public : s.cidr_block])) == 2
    error_message = "Each zone needs its own subnet range."
  }

  assert {
    condition     = aws_lb.ingress.enable_cross_zone_load_balancing
    error_message = "Traffic must reach healthy nodes in other zones while a node is replaced."
  }
}

run "two_zones" {
  command = plan

  assert {
    condition     = local.on_demand_zones == tolist(["us-west-1a"]) && local.spot_zones == tolist(["us-west-1a", "us-west-1c"])
    error_message = "With two zones, the Spot nodes must use both, so a Spot shortage in one can't take out both nodes."
  }

  assert {
    condition     = toset(keys(aws_autoscaling_attachment.ingress)) == toset(["on_demand-http", "on_demand-https", "spot-http", "spot-https"])
    error_message = "Both node groups must receive traffic on both ports."
  }
}

run "three_zones" {
  command = plan

  variables {
    region             = "us-west-2"
    availability_zones = ["us-west-2a", "us-west-2b", "us-west-2c"]
  }

  assert {
    condition     = local.on_demand_zones == tolist(["us-west-2a"]) && local.spot_zones == tolist(["us-west-2b", "us-west-2c"])
    error_message = "With three zones, the two node groups must use different ones, so the three nodes cover all three."
  }
}

run "too_few_zones" {
  command = plan

  override_data {
    target = data.aws_availability_zones.available
    values = { names = ["us-west-1a"] }
  }

  expect_failures = [aws_vpc.this]
}

run "ingress_works_from_inside_the_cluster" {
  command = plan

  assert {
    condition     = alltrue([for t in aws_lb_target_group.ingress : t.preserve_client_ip == "false" && t.proxy_protocol_v2])
    error_message = "Client IP preservation breaks node-to-self connections (cert-manager's self-check); use the proxy protocol."
  }
}

run "node_patching_targets_each_node_group" {
  command = plan

  assert {
    condition     = { for k, s in aws_scheduler_schedule.node_patching : k => jsondecode(s.target[0].input).NodegroupName } == { on_demand = "pog-on-demand", spot = "pog-spot" }
    error_message = "Each node group needs its own patch schedule."
  }

  assert {
    condition     = length(distinct([for s in aws_scheduler_schedule.node_patching : s.schedule_expression])) == 2
    error_message = "The groups must not be patched at the same time."
  }

  assert {
    condition     = alltrue([for s in aws_scheduler_schedule.node_patching : s.target[0].arn == "arn:aws:scheduler:::aws-sdk:eks:updateNodegroupVersion"])
    error_message = "The patch schedule must call eks:UpdateNodegroupVersion."
  }
}

run "on_demand_and_budget" {
  command = plan

  variables {
    on_demand_node_count = 3
    spot_node_count      = 0
    budget_alert_email   = "ops@example.com"
  }

  assert {
    condition     = keys(local.node_groups) == ["on_demand"] && local.on_demand_zones == local.availability_zones && length(aws_iam_service_linked_role.spot) == 0
    error_message = "Without Spot, On-Demand must cover all zones and the Spot role must be skipped."
  }

  assert {
    condition     = length(aws_budgets_budget.monthly) == 1
    error_message = "A budget should be created when an alert email is set."
  }
}

run "all_spot_covers_every_zone" {
  command = plan

  variables {
    on_demand_node_count = 0
    spot_node_count      = 3
  }

  assert {
    condition     = keys(local.node_groups) == ["spot"] && local.spot_zones == local.availability_zones
    error_message = "With no On-Demand nodes, Spot must cover all zones."
  }
}

run "at_least_one_node" {
  command = plan

  variables {
    on_demand_node_count = 0
    spot_node_count      = 0
  }

  expect_failures = [var.on_demand_node_count]
}
