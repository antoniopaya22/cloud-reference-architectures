locals {
  # Not a deployment environment: the one-off root that every other root depends on.
  environment = "bootstrap"
}

module "stack" {
  source = "../../stack"

  project = var.project

  github_owner         = var.github_owner
  github_repository    = var.github_repository
  github_owner_id      = var.github_owner_id
  github_repository_id = var.github_repository_id
  github_environment   = "production"
  protected_branch     = "main"
  plan_workflow        = ".github/workflows/plan.yml"
  apply_workflow       = ".github/workflows/apply.yml"

  create_oidc_provider = var.create_oidc_provider
  apply_policy_arns    = var.apply_policy_arns

  noncurrent_version_days = 90
  object_lock_enabled     = var.object_lock_enabled
}
