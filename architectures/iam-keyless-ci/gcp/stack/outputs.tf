output "state_bucket" {
  description = "Bucket for every stack's state: pass it as -backend-config=bucket=<value>."
  value       = google_storage_bucket.state.name
}

output "workload_identity_provider" {
  description = "Full provider name for google-github-actions/auth (workload_identity_provider)."
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "plan_service_account" {
  description = "Service account for terraform plan on pull requests (service_account in plan.yml)."
  value       = google_service_account.plan.email
}

output "apply_service_account" {
  description = "Service account for terraform apply on the protected branch (service_account in apply.yml)."
  value       = google_service_account.apply.email
}
