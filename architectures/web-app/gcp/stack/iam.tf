# The API's own identity. Only what it uses: log in to this Cloud SQL instance and the cache
# with IAM, and read its one secret.
resource "google_service_account" "api" {
  account_id   = "${local.name}-api"
  display_name = "${local.name} API (Cloud Run)"

  lifecycle {
    precondition {
      condition     = length("${local.name}-api") <= 30
      error_message = "service account ids are limited to 30 characters: shorten project or environment."
    }
  }
}

locals {
  api_member  = "serviceAccount:${google_service_account.api.email}"
  db_resource = "projects/${local.project_id}/instances/${google_sql_database_instance.main.name}"
}

# Cloud SQL roles are project-level; the condition narrows them to this instance.
resource "google_project_iam_member" "api_sql" {
  for_each = toset(["roles/cloudsql.client", "roles/cloudsql.instanceUser"])

  project = local.project_id
  role    = each.value
  member  = local.api_member

  condition {
    title      = "only-${google_sql_database_instance.main.name}"
    expression = "resource.name == \"${local.db_resource}\" && resource.type == \"sqladmin.googleapis.com/Instance\""
  }
}

# Memorystore IAM auth: lets the service account open connections with an access token.
resource "google_project_iam_member" "api_cache" {
  project = local.project_id
  role    = "roles/memorystore.dbConnectionUser"
  member  = local.api_member
}

resource "google_secret_manager_secret_iam_member" "api_reads_app_secret" {
  secret_id = google_secret_manager_secret.app.id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.api_member
}
