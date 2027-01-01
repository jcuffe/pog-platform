# ---------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------

variable "name" {
  description = "Project/cluster name. Prefixes AWS resources, names the EKS cluster, and selects the Flux path clusters/<name>."
  type        = string
  default     = "pog"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,16}[a-z0-9]$", var.name))
    error_message = "name must be 2-18 lowercase letters, digits or hyphens, starting with a letter and not ending with a hyphen."
  }
}

variable "account_id" {
  description = "AWS account the platform belongs to. OpenTofu refuses to run against any other."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.account_id))
    error_message = "account_id must be 12 digits."
  }
}

variable "region" {
  description = "AWS region. The state bucket is in the same one, so also change `aws-region` in .github/workflows/infrastructure.yaml."
  type        = string
  default     = "us-west-1"
}

variable "availability_zones" {
  description = "Zones for the cluster and its nodes. When null, up to three that support EKS and offer every type in `instance_types`. us-west-1 has two for newer accounts. Pin this after the first apply, so a change in AWS's offerings can't move subnets."
  type        = list(string)
  default     = null

  validation {
    condition     = var.availability_zones == null || length(coalesce(var.availability_zones, [])) >= 2
    error_message = "EKS needs subnets in at least two availability zones."
  }
}

variable "tags" {
  description = "Extra tags applied to every resource."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Public endpoint
# ---------------------------------------------------------------------------

variable "domain" {
  description = "DNS zone created in Route53 for platform apps (e.g. \"example.com\" or a delegated subdomain such as \"apps.example.com\"). Apex and wildcard records point at the load balancer."
  type        = string
}

variable "acme_email" {
  description = "Contact email for the Let's Encrypt ACME account."
  type        = string
}

# ---------------------------------------------------------------------------
# Kubernetes
# ---------------------------------------------------------------------------

variable "kubernetes_version" {
  description = "EKS Kubernetes version. Upgrade one minor version at a time."
  type        = string
  default     = "1.37"
}

variable "cluster_admin_users" {
  description = "IAM users who administer the cluster, besides GitHub Actions. They must already exist."
  type        = list(string)
  default     = ["pog.admin"]
}

variable "addon_versions" {
  description = "Pinned EKS add-on versions by name (vpc-cni, kube-proxy, coredns, metrics-server). Unlisted add-ons install at EKS's default version and then stay there."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Nodes
# ---------------------------------------------------------------------------

variable "on_demand_node_count" {
  description = "Nodes that AWS can't reclaim. AWS's free trial covers one t4g.small running all month, until 31 December 2027."
  type        = number
  default     = 1

  validation {
    condition     = var.on_demand_node_count >= 0 && var.on_demand_node_count + var.spot_node_count >= 1
    error_message = "The cluster needs at least one node."
  }
}

variable "spot_node_count" {
  description = "Nodes on Spot capacity, which is cheaper but can be reclaimed at two minutes' notice. Three small nodes in total can lose any one and still have pod slots for the whole platform."
  type        = number
  default     = 2

  validation {
    condition     = var.spot_node_count >= 0
    error_message = "spot_node_count can't be negative."
  }
}

variable "instance_types" {
  description = "Instance types the node groups may launch. All must match `architecture` and should have the same size. More types give Spot more capacity to draw on."
  type        = list(string)
  default     = ["t4g.small"]

  validation {
    condition     = length(var.instance_types) > 0
    error_message = "At least one instance type is required."
  }
}

variable "architecture" {
  description = "CPU architecture of the instance types: \"arm64\" (Graviton) or \"amd64\" (x86)."
  type        = string
  default     = "arm64"

  validation {
    condition     = contains(["arm64", "amd64"], var.architecture)
    error_message = "architecture must be \"arm64\" or \"amd64\"."
  }
}

variable "create_spot_service_linked_role" {
  description = "Create the account-wide role that Spot needs. Set false if the account already has AWSServiceRoleForEC2Spot."
  type        = bool
  default     = true
}

variable "cpu_credits" {
  description = "Credit mode for burstable (T-family) instances. \"standard\" throttles CPU when credits run out, so there are never surplus charges; \"unlimited\" bursts at extra cost. Set null if instance_types includes non-burstable types."
  type        = string
  default     = "standard"

  validation {
    condition     = var.cpu_credits == null || contains(["standard", "unlimited"], coalesce(var.cpu_credits, "standard"))
    error_message = "cpu_credits must be \"standard\", \"unlimited\" or null."
  }
}

variable "node_volume_size" {
  description = "Node root volume size in GiB (OS, container images, logs)."
  type        = number
  default     = 20
}

variable "node_update_strategy" {
  description = "\"MINIMAL\" removes a node before replacing it, so it fits in a new account's EC2 quota. \"DEFAULT\" adds up to two nodes per zone first, which needs a higher quota and can use up the free trial hours."
  type        = string
  default     = "MINIMAL"

  validation {
    condition     = contains(["DEFAULT", "MINIMAL"], var.node_update_strategy)
    error_message = "node_update_strategy must be \"DEFAULT\" or \"MINIMAL\"."
  }
}

variable "node_patch_schedules" {
  description = "When each node group moves to the latest patched image, as EventBridge Scheduler expressions in UTC. Keep them apart, so only one node is out at a time."
  type        = object({ on_demand = string, spot = string })
  default = {
    on_demand = "cron(0 9 ? * TUE *)"
    spot      = "cron(0 9 ? * WED *)"
  }
}

variable "vpc_cidr" {
  description = "VPC CIDR. Pods get addresses from it too."
  type        = string
  default     = "10.0.0.0/16"
}

# ---------------------------------------------------------------------------
# Cost guardrail
# ---------------------------------------------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly AWS cost budget. You get an email at 80% of actual spend and at 100% of forecast spend."
  type        = number
  default     = 160
}

variable "budget_alert_email" {
  description = "Where to send budget alerts. When null, no budget is created."
  type        = string
  default     = null
}
