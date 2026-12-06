# ---------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------

variable "name" {
  description = "Project/cluster name. Prefixes AWS resources, names the k3s node, and selects the Flux path clusters/<name>."
  type        = string
  default     = "pog"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,20}$", var.name))
    error_message = "name must be 2-21 lowercase letters, digits or hyphens, starting with a letter."
  }
}

variable "region" {
  description = "AWS region."
  type        = string
  default     = "us-east-1"
}

variable "availability_zone" {
  description = "Availability zone for the node and its data volume (EBS volumes are AZ-bound). Defaults to the region's first AZ (\"<region>a\")."
  type        = string
  default     = null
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
  description = "DNS zone created in Route53 for platform apps (e.g. \"example.com\" or a delegated subdomain such as \"apps.example.com\"). Apex and wildcard records point at the node."
  type        = string
}

variable "acme_email" {
  description = "Contact email for the Let's Encrypt ACME account."
  type        = string
}

# ---------------------------------------------------------------------------
# GitOps
# ---------------------------------------------------------------------------

variable "git_repository_url" {
  description = "HTTPS URL of this repository. Flux clones it anonymously, so it must be public (see docs/operations.md to use a private repo)."
  type        = string
  default     = "https://github.com/jcuffe/pog-platform"
}

variable "git_branch" {
  description = "Branch Flux reconciles from. Must match ref.branch in clusters/<name>/flux-system/gotk-sync.yaml."
  type        = string
  default     = "master"
}

# ---------------------------------------------------------------------------
# Compute
# ---------------------------------------------------------------------------

variable "use_spot" {
  description = "Run the node on Spot capacity (about 60-70% cheaper, but AWS may reclaim it with 2 minutes' notice; the node is then rebuilt automatically). Set false for On-Demand."
  type        = bool
  default     = true
}

variable "instance_types" {
  description = "Instance types the auto-scaling group may launch, in priority order. All must match `architecture`. Adding similar types (e.g. \"t4g.large\") improves Spot availability."
  type        = list(string)
  default     = ["t4g.medium"]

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

variable "cpu_credits" {
  description = "Credit mode for burstable (T-family) instances. \"standard\" throttles CPU when credits run out, so there are never surplus charges; \"unlimited\" bursts indefinitely at extra cost. Set null if instance_types includes non-burstable types."
  type        = string
  default     = "standard"

  validation {
    condition     = var.cpu_credits == null || contains(["standard", "unlimited"], coalesce(var.cpu_credits, "standard"))
    error_message = "cpu_credits must be \"standard\", \"unlimited\" or null."
  }
}

variable "ubuntu_release" {
  description = "Ubuntu LTS release for the node image."
  type        = string
  default     = "24.04"
}

variable "ami_id" {
  description = "Pin a specific AMI. When null, the latest Canonical Ubuntu image for `ubuntu_release`/`architecture` is used, so a new Canonical release shows up as a node replacement in the next plan."
  type        = string
  default     = null
}

variable "root_volume_size" {
  description = "Root volume size in GiB (OS only; cluster data lives on the data volume)."
  type        = number
  default     = 10
}

variable "data_volume_size" {
  description = "Persistent data volume size in GiB. Holds k3s state, container images and PersistentVolumes. Can be grown later (gp3 resizes online)."
  type        = number
  default     = 20
}

variable "data_volume_snapshot_retention" {
  description = "Number of daily data-volume snapshots kept by Data Lifecycle Manager."
  type        = number
  default     = 7
}

# ---------------------------------------------------------------------------
# Kubernetes
# ---------------------------------------------------------------------------

variable "k3s_version" {
  description = "k3s release to install (https://github.com/k3s-io/k3s/releases). Changing it replaces the node; the data volume carries the cluster across."
  type        = string
  default     = "v1.37.3+k3s1"
}

variable "vpc_cidr" {
  description = "VPC CIDR. Must not overlap k3s's pod (10.42.0.0/16) or service (10.43.0.0/16) ranges."
  type        = string
  default     = "10.0.0.0/16"
}

# ---------------------------------------------------------------------------
# Cost guardrail
# ---------------------------------------------------------------------------

variable "monthly_budget_usd" {
  description = "Monthly AWS cost budget. You get an email at 80% of actual spend and at 100% of forecast spend."
  type        = number
  default     = 30
}

variable "budget_alert_email" {
  description = "Where to send budget alerts. When null, no budget is created."
  type        = string
  default     = null
}
