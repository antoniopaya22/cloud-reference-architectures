locals {
  # Not a deployment environment: the one-off root that every other root depends on.
  environment = "bootstrap"
}

module "stack" {
  source = "../../stack"

  project  = var.project
  location = var.location
  tags     = local.tags

  github_owner         = var.github_owner
  github_repository    = var.github_repository
  github_owner_id      = var.github_owner_id
  github_repository_id = var.github_repository_id
  github_environment   = "production"

  plan_roles             = ["Reader"]
  apply_scope            = var.apply_scope
  apply_roles            = ["Contributor"]
  apply_assignable_roles = var.apply_assignable_roles

  state_replication_type     = "GZRS"
  soft_delete_days           = 30
  noncurrent_version_days    = 90
  allowed_ip_ranges          = var.allowed_ip_ranges
  log_analytics_workspace_id = var.log_analytics_workspace_id
  lock_bootstrap_resources   = var.lock_bootstrap_resources
}
