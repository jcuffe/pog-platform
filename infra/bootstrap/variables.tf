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
