terraform {
  required_version = ">= 1.11"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
}

# Runs from the seed project in the bootstrap folder (state bucket and CI identity live there).
# Organization-level resources ignore `project`; billing budgets and org policy calls are billed and
# quota-checked against billing_project.
provider "google" {
  project               = var.gcp_project_id
  region                = var.region
  billing_project       = var.gcp_project_id
  user_project_override = true

  default_labels = {
    project     = var.project
    environment = local.environment
    managed-by  = "terraform"
    repository  = var.repository_label
    case        = "landing-zone"
  }
}
