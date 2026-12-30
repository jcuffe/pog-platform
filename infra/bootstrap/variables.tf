variable "name" {
  description = "Project name. Used as a prefix for every AWS resource. Must match the platform stack's `name`."
  type        = string
  default     = "pog"
}

variable "region" {
  description = "AWS region for the state bucket. Normally the same region as the platform."
  type        = string
  default     = "us-east-1"
}

variable "noncurrent_version_retention_days" {
  description = "How long superseded state versions are kept (they are your undo history)."
  type        = number
  default     = 90
}

variable "github_repository" {
  description = "Repository whose approved workflow runs may manage this account, as owner@owner-id/name@repository-id. GitHub identifies repositories created after 15 July 2026 this way: https://docs.github.com/en/actions/reference/security/oidc"
  type        = string
  default     = "jcuffe@939223/pog-platform@1484471780"
}

variable "allow_destroy" {
  description = "Lets the state bucket be deleted along with everything in it. Set only by `scripts/bootstrap-aws.sh down`."
  type        = bool
  default     = false
}
