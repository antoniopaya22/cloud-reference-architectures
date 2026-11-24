terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.aws_account_id]

  default_tags {
    tags = {
      project     = var.project
      environment = local.environment
      managed-by  = "terraform"
      repository  = var.repository
      case        = "iam-keyless-ci"
    }
  }
}
