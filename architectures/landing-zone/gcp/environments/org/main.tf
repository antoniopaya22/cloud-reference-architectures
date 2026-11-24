locals {
  environment = "org"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment

  org_id               = var.org_id
  billing_account      = var.billing_account
  allowed_customer_ids = var.allowed_customer_ids
  allowed_locations    = var.allowed_locations
  projects             = var.projects
  folder_iam           = var.folder_iam
  budget_alert_emails  = var.budget_alert_emails
  budget_currency      = var.budget_currency

  log_bucket_location = "eu"
  log_retention_days  = 365
  lock_log_bucket     = false # true makes the retention irreversible; decide before real audits rely on it
}
