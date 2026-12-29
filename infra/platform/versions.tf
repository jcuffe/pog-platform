terraform {
  # 1.12+ can use `aws login` sessions for the S3 backend (docs/aws-account.md).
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
  region = var.region

  default_tags {
    tags = merge(var.tags, {
      Project   = var.name
      Stack     = "platform"
      ManagedBy = "opentofu"
    })
  }
}
