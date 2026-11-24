data "google_client_config" "this" {}

locals {
  name       = "${var.project}-ci"
  project_id = data.google_client_config.this.project

  # Bucket names are global: a short suffix derived from the GCP project keeps them unique and stable.
  suffix       = substr(sha256("${local.project_id}/${local.name}"), 0, 6)
  state_bucket = var.state_bucket_name != "" ? var.state_bucket_name : "${var.project}-tfstate-${local.suffix}"

  # This stack's own state lives in the bucket it creates; CI must never write it.
  bootstrap_state_prefix = "${var.project}/iam-keyless-ci/"

  # GitHub OIDC claims. `sub` keeps names; the repository and owner IDs are checked as well, so a
  # renamed or recreated repository with the same name never matches.
  github_repo    = "${var.github_owner}/${var.github_repository}"
  subject_prefix = var.github_immutable_subject ? "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repository}@${var.github_repository_id}" : "repo:${local.github_repo}"
  plan_subject   = "${local.subject_prefix}:pull_request"
  apply_subject  = "${local.subject_prefix}:environment:${var.github_environment}"
  plan_job_ref   = "${local.github_repo}/${var.plan_workflow}@refs/pull/"
  apply_job_ref  = "${local.github_repo}/${var.apply_workflow}@refs/heads/${var.protected_branch}"
  apply_git_ref  = "refs/heads/${var.protected_branch}"

  workload_roles = {
    plan  = { for pair in setproduct(var.workload_project_ids, var.plan_roles) : "${pair[0]}/${pair[1]}" => { project = pair[0], role = pair[1] } }
    apply = { for pair in setproduct(var.workload_project_ids, var.apply_roles) : "${pair[0]}/${pair[1]}" => { project = pair[0], role = pair[1] } }
  }
}

# APIs the stack uses. They stay enabled on destroy: other stacks in the project may rely on them.
resource "google_project_service" "apis" {
  for_each = toset([
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "storage.googleapis.com",
    "cloudresourcemanager.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}

# Roles granted at project level in the bootstrap project could reach the pool, the service accounts
# and the bucket. Keep the workload projects separate (the deny policy covers the shared case).
check "workload_projects_exclude_bootstrap" {
  assert {
    condition     = !contains(var.workload_project_ids, local.project_id) || var.enable_deny_policy
    error_message = "workload_project_ids contains the bootstrap project: the apply roles there can change the CI service accounts, the pool and the state bucket unless enable_deny_policy is true."
  }
}
