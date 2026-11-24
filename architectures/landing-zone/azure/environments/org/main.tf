locals {
  environment = "org"

  tags = {
    project     = var.project
    environment = local.environment
    managed-by  = "terraform"
    repository  = var.repository
    case        = "landing-zone"
  }
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  location    = var.location
  tags        = local.tags

  subscriptions          = var.subscriptions
  billing_scope_id       = var.billing_scope_id
  allowed_locations      = var.allowed_locations
  group_role_assignments = var.group_role_assignments
  budget_alert_emails    = var.budget_alert_emails

  defender_plans     = ["arm", "keyvaults", "storage"]
  log_retention_days = 90
  log_daily_quota_gb = -1
}
