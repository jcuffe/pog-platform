terraform {
  # CI pins the exact version (.github/workflows/).
  required_version = ">= 1.12"

  # The workflow supplies the bucket and region (scripts/ci-tofu.sh).
  backend "s3" {
    key          = "platform/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = merge(var.tags, {
      Project   = var.name
      Stack     = "platform"
      ManagedBy = "opentofu"
    })
  }
}
