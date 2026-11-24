# Workload Identity Federation for GitHub Actions.
#
# The provider only accepts tokens from this repository (immutable IDs). Each token is then mapped to
# attribute.ci_role, computed from several claims at once because a principalSet can filter on a
# single attribute only:
#   plan  = pull_request event, PR subject, plan workflow file
#   apply = protected-environment subject, protected branch, apply workflow file on that branch
#   none  = anything else, refused by the attribute condition
resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "${local.name}-github"
  display_name              = "GitHub Actions (${var.project})"
  description               = "CI identities for ${local.github_repo}"

  depends_on = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub OIDC"

  attribute_mapping = {
    "google.subject"                = "assertion.sub"
    "attribute.repository"          = "assertion.repository"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.ci_role"             = local.ci_role_expression
  }

  attribute_condition = join(" && ", [
    "(assertion.sub == '${local.plan_subject}' || assertion.sub == '${local.apply_subject}')",
    "assertion.repository_id == '${var.github_repository_id}'",
    "assertion.repository_owner_id == '${var.github_owner_id}'",
    "attribute.ci_role != 'none'",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  # checkov:skip=CKV_GCP_125:The condition pins sub, repository_id and repository_owner_id (asserted in tests/stack.tftest.hcl). Checkov cannot resolve it (built from required variables), and its owner/repo regex rejects GitHub's immutable subject repo:<owner>@<id>/<repo>@<id> anyway.
}

locals {
  ci_role_expression = join(" ", [
    "(assertion.event_name == 'pull_request' && assertion.sub == '${local.plan_subject}' && assertion.job_workflow_ref.startsWith('${local.plan_job_ref}')) ? 'plan' :",
    "(assertion.sub == '${local.apply_subject}' && assertion.ref == '${local.apply_git_ref}' && assertion.job_workflow_ref == '${local.apply_job_ref}') ? 'apply' :",
    "'none'",
  ])

  principal_set = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.ci_role"
}
