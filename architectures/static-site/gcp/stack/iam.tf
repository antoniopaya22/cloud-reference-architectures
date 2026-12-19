# The form's own identity: create submissions, read its one secret. Nothing else.
resource "google_service_account" "form" {
  account_id   = "${local.sa_prefix}-form"
  display_name = "${local.name} static-site form runtime"
}

resource "google_storage_bucket_iam_member" "form_creates_submissions" {
  bucket = google_storage_bucket.submissions.name
  role   = "roles/storage.objectCreator"
  member = google_service_account.form.member
}

resource "google_secret_manager_secret_iam_member" "form_reads_hmac" {
  secret_id = google_secret_manager_secret.hmac.id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.form.member
}

# Cloud Build identity for the function: reads the source, pushes the image, writes build logs.
# Without it, builds run as the default compute service account, which is usually far broader.
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} static-site form build"
}

resource "google_project_iam_member" "build_logs" {
  project = local.project_id
  role    = "roles/logging.logWriter"
  member  = google_service_account.build.member
}

resource "google_storage_bucket_iam_member" "build_source" {
  bucket = google_storage_bucket.source.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.build.member
}

resource "google_artifact_registry_repository_iam_member" "build_push" {
  location   = google_artifact_registry_repository.form.location
  repository = google_artifact_registry_repository.form.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}
