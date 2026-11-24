# Optional IAM deny policy on the bootstrap project. Deny wins over any allow, so even if someone
# later grants the CI service accounts a broad role here, they still cannot touch what this stack owns.
# Deny conditions can only match resource tags, so the rule covers these permissions project-wide;
# that is fine because nothing else should run in the bootstrap project.
resource "google_iam_deny_policy" "protect_bootstrap" {
  count = var.enable_deny_policy ? 1 : 0

  parent       = urlencode("cloudresourcemanager.googleapis.com/projects/${local.project_id}")
  name         = "${local.name}-protect-bootstrap"
  display_name = "CI cannot change its own identities or the state bucket"

  rules {
    description = "Both CI service accounts: no service account, pool, bucket or project IAM changes"
    deny_rule {
      denied_principals = [
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.plan.email}",
        "principal://iam.googleapis.com/projects/-/serviceAccounts/${google_service_account.apply.email}",
      ]
      denied_permissions = [
        "iam.googleapis.com/serviceAccounts.delete",
        "iam.googleapis.com/serviceAccounts.disable",
        "iam.googleapis.com/serviceAccounts.enable",
        "iam.googleapis.com/serviceAccounts.undelete",
        "iam.googleapis.com/serviceAccounts.update",
        "iam.googleapis.com/serviceAccounts.setIamPolicy",
        "iam.googleapis.com/serviceAccountKeys.create",
        "iam.googleapis.com/workloadIdentityPools.create",
        "iam.googleapis.com/workloadIdentityPools.update",
        "iam.googleapis.com/workloadIdentityPools.delete",
        "iam.googleapis.com/workloadIdentityPools.undelete",
        "iam.googleapis.com/workloadIdentityPoolProviders.create",
        "iam.googleapis.com/workloadIdentityPoolProviders.update",
        "iam.googleapis.com/workloadIdentityPoolProviders.delete",
        "iam.googleapis.com/workloadIdentityPoolProviders.undelete",
        "storage.googleapis.com/buckets.delete",
        "storage.googleapis.com/buckets.update",
        "storage.googleapis.com/buckets.setIamPolicy",
        "cloudresourcemanager.googleapis.com/projects.setIamPolicy",
      ]
    }
  }
}
