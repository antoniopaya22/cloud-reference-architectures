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

  workload_project_ids = var.workload_project_ids
  plan_roles           = ["roles/viewer"]
  apply_roles          = var.apply_roles
  enable_deny_policy   = var.enable_deny_policy

  state_location          = var.state_location
  kms_key_name            = var.kms_key_name
  noncurrent_version_days = 90
  soft_delete_days        = 30
}
