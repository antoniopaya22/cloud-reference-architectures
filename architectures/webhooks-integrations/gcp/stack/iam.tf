# One identity per component, each with only what it uses. The Firestore grant is a project role with a
# condition that narrows it to the inbox database; everything else is granted on the resource itself.

resource "google_service_account" "receiver" {
  account_id   = "${local.sa_prefix}-receiver"
  display_name = "${local.name} webhook receiver: reads signing secrets, writes the inbox, publishes"
}

resource "google_service_account" "processor" {
  account_id   = "${local.sa_prefix}-processor"
  display_name = "${local.name} webhook processor: reads and marks inbox events"
}

# Separate from the processor's runtime identity: it can only invoke the processor, nothing else.
resource "google_service_account" "push" {
  account_id   = "${local.sa_prefix}-proc-push"
  display_name = "${local.name} Pub/Sub push identity for the processor"
}

# Cloud Build identity for the function. Without it, builds run as the default compute service account.
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} function builds"
}

# --- receiver ------------------------------------------------------------------------------------------

# The signing secrets: the receiver is the only identity of the stack that can read them.
resource "google_secret_manager_secret_iam_member" "receiver_reads_signing_secret" {
  for_each = var.webhook_providers

  secret_id = google_secret_manager_secret.signing[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = google_service_account.receiver.member
}

resource "google_pubsub_topic_iam_member" "receiver_publishes" {
  topic  = google_pubsub_topic.webhooks.id
  role   = "roles/pubsub.publisher"
  member = google_service_account.receiver.member
}

# --- receiver and processor: the inbox database only -------------------------------------------------------

resource "google_project_iam_member" "inbox_users" {
  for_each = {
    receiver  = google_service_account.receiver.member
    processor = google_service_account.processor.member
  }

  project = local.project_id
  role    = "roles/datastore.user"
  member  = each.value

  condition {
    title       = "only-${google_firestore_database.inbox.name}"
    description = "Limits the grant to the inbox database of this stack."
    expression  = "resource.name == \"projects/${local.project_id}/databases/${google_firestore_database.inbox.name}\""
  }
}

# --- push identity -----------------------------------------------------------------------------------------

resource "google_cloud_run_v2_service_iam_member" "push_invokes_processor" {
  name     = google_cloudfunctions2_function.processor.name
  location = google_cloudfunctions2_function.processor.location
  role     = "roles/run.invoker"
  member   = google_service_account.push.member
}

# --- function builds ---------------------------------------------------------------------------------------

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
  location   = google_artifact_registry_repository.functions.location
  repository = google_artifact_registry_repository.functions.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}
