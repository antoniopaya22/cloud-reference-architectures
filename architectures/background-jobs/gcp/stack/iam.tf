# One identity per component, each with only what it uses.

# Producer: publish to the jobs topic (nothing else in Pub/Sub) and read/write job status in this database.
resource "google_service_account" "api" {
  account_id   = "${local.sa_prefix}-api"
  display_name = "${local.name} background-jobs producer"
}

resource "google_pubsub_topic_iam_member" "api_publish" {
  topic  = google_pubsub_topic.jobs.id
  role   = "roles/pubsub.publisher"
  member = google_service_account.api.member
}

# Worker: no Pub/Sub role at all (push delivers the message, the HTTP status acks it), job status in this
# database, and create-only access to the results bucket (it cannot read, list, overwrite or delete).
resource "google_service_account" "worker" {
  account_id   = "${local.sa_prefix}-worker"
  display_name = "${local.name} background-jobs worker"
}

resource "google_storage_bucket_iam_member" "worker_results" {
  bucket = google_storage_bucket.results.name
  role   = "roles/storage.objectCreator"
  member = google_service_account.worker.member
}

resource "google_project_iam_member" "firestore" {
  for_each = {
    api    = google_service_account.api.member
    worker = google_service_account.worker.member
  }

  project = data.google_client_config.this.project
  role    = "roles/datastore.user"
  member  = each.value

  condition {
    title       = "only-${google_firestore_database.jobs.name}"
    description = "Limits the grant to the job status database of this stack."
    expression  = "resource.name == \"projects/${data.google_client_config.this.project}/databases/${google_firestore_database.jobs.name}\""
  }
}

# Push identity: Pub/Sub signs an OIDC token as this account; it may only invoke the worker.
resource "google_service_account" "push" {
  account_id   = "${local.sa_prefix}-push"
  display_name = "${local.name} background-jobs push delivery"
}

resource "google_cloud_run_v2_service_iam_member" "push_invokes_worker" {
  name     = google_cloudfunctions2_function.worker.name
  location = google_cloudfunctions2_function.worker.location
  role     = "roles/run.invoker"
  member   = google_service_account.push.member
}

# Lets the Pub/Sub service agent mint tokens for the push identity only (needed in projects created
# before April 2021; harmless afterwards).
resource "google_service_account_iam_member" "pubsub_mints_push_tokens" {
  service_account_id = google_service_account.push.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.pubsub_agent
}

# Callers of the producer: no allUsers, only the members you list (users, groups, service accounts).
resource "google_cloud_run_v2_service_iam_member" "api_invokers" {
  for_each = toset(var.api_invoker_members)

  name     = google_cloudfunctions2_function.api.name
  location = google_cloudfunctions2_function.api.location
  role     = "roles/run.invoker"
  member   = each.value
}

# Cloud Build identity for both functions: reads the source, pushes the images, writes build logs.
# Without it, builds run as the default compute service account, which is usually far broader.
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} background-jobs build"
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
  location   = google_artifact_registry_repository.functions.location
  repository = google_artifact_registry_repository.functions.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}
