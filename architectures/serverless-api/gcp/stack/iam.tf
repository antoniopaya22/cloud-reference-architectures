# The function's own identity: read and write documents in this database only, nothing else.
resource "google_service_account" "api" {
  account_id   = "${local.sa_prefix}-api"
  display_name = "${local.name} serverless-api runtime"
}

resource "google_project_iam_member" "api_firestore" {
  project = data.google_client_config.this.project
  role    = "roles/datastore.user"
  member  = google_service_account.api.member

  condition {
    title       = "only-${google_firestore_database.items.name}"
    description = "Limits the grant to the items database of this stack."
    expression  = "resource.name == \"projects/${data.google_client_config.this.project}/databases/${google_firestore_database.items.name}\""
  }
}

# Cloud Build identity for the function: reads the source, pushes the image, writes build logs.
# Without it, builds run as the default compute service account, which is usually far broader.
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} serverless-api build"
}

resource "google_project_iam_member" "build_logs" {
  project = data.google_client_config.this.project
  role    = "roles/logging.logWriter"
  member  = google_service_account.build.member
}

resource "google_storage_bucket_iam_member" "build_source" {
  bucket = google_storage_bucket.source.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.build.member
}

resource "google_artifact_registry_repository_iam_member" "build_push" {
  location   = google_artifact_registry_repository.api.location
  repository = google_artifact_registry_repository.api.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}
