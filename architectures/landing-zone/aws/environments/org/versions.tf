terraform {
  required_version = ">= 1.11"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.74"
    }
  }
}

locals {
  default_tags = {
    project     = var.project
    environment = local.environment
    managed-by  = "terraform"
    repository  = var.repository
    case        = "landing-zone"
  }
}

# Management account: run this root with management-account credentials (or the CI role there).
# The stack derives the log-archive and security providers from it by assuming
# OrganizationAccountAccessRole in those accounts (see stack/providers.tf).
provider "aws" {
  region              = var.region
  allowed_account_ids = [var.management_account_id]

  default_tags {
    tags = local.default_tags
  }
}
