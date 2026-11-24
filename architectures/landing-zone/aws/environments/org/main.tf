locals {
  environment = "org"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region
  tags        = local.default_tags

  log_archive_account_id = var.log_archive_account_id
  security_account_id    = var.security_account_id

  accounts                    = var.accounts
  allowed_regions             = var.allowed_regions
  identity_center_assignments = var.identity_center_assignments
  budget_alert_emails         = var.budget_alert_emails

  log_retention_days   = 365
  log_object_lock_days = 0 # set before the first apply (e.g. 365) to make the trail write-once
}
