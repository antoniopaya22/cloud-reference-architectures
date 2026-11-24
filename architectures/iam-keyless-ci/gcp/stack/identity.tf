# One service account per CI role. GitHub tokens are exchanged for short-lived access tokens of these
# accounts; no key is ever created (the deny policy forbids it when enabled).
resource "google_service_account" "plan" {
  account_id   = "${local.name}-plan"
  display_name = "terraform plan (pull requests of ${local.github_repo})"
  description  = "Read-only CI identity; bootstrap stack iam-keyless-ci"
}

resource "google_service_account" "apply" {
  account_id   = "${local.name}-apply"
  display_name = "terraform apply (${var.protected_branch} of ${local.github_repo})"
  description  = "Deploy CI identity; bootstrap stack iam-keyless-ci"
}

resource "google_service_account_iam_member" "plan_wif" {
  service_account_id = google_service_account.plan.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.principal_set}/plan"
}

resource "google_service_account_iam_member" "apply_wif" {
  service_account_id = google_service_account.apply.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.principal_set}/apply"
}

# Roles in the workload projects. Nothing is granted on the bootstrap project itself: the CI service
# accounts reach it only through the bucket bindings in state.tf.
resource "google_project_iam_member" "plan" {
  for_each = local.workload_roles.plan

  project = each.value.project
  role    = each.value.role
  member  = google_service_account.plan.member
}

resource "google_project_iam_member" "apply" {
  for_each = local.workload_roles.apply

  project = each.value.project
  role    = each.value.role
  member  = google_service_account.apply.member
}
