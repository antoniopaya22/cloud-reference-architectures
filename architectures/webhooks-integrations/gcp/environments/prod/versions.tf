terraform {
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.8"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

provider "google" {
  project = var.gcp_project_id
  region  = var.region

  default_labels = {
    project     = var.project
    environment = local.environment
    managed-by  = "terraform"
    repository  = var.repository
    case        = "webhooks-integrations"
  }
}
