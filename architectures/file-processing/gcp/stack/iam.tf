# One identity per component, each with only what it uses on the resources of this stack.

# --- API: signs upload URLs for "incoming" and keeps file records ---------------------------------------
resource "google_service_account" "api" {
  account_id   = "${local.sa_prefix}-api"
  display_name = "${local.name} file-processing API"
}

# A V4 signed URL carries the signer's permissions: the API can only create objects in "incoming".
resource "google_storage_bucket_iam_member" "api_incoming" {
  bucket = google_storage_bucket.incoming.name
  role   = "roles/storage.objectCreator"
  member = google_service_account.api.member
}

# Keyless signing: the API signs with IAM signBlob on its own account, no exported key.
resource "google_service_account_iam_member" "api_signs_as_itself" {
  service_account_id = google_service_account.api.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = google_service_account.api.member
}

resource "google_project_iam_member" "api_firestore" {
  project = data.google_client_config.this.project
  role    = "roles/datastore.user"
  member  = google_service_account.api.member

  condition {
    title       = "only-${google_firestore_database.files.name}"
    description = "Limits the grant to the files database of this stack."
    expression  = "resource.name == \"projects/${data.google_client_config.this.project}/databases/${google_firestore_database.files.name}\""
  }
}

# --- Scanner: reads incoming, moves to clean or quarantine, maintains the signature mirror ---------------
resource "google_service_account" "scanner" {
  account_id   = "${local.sa_prefix}-scanner"
  display_name = "${local.name} malware scanner"
}

locals {
  # The scanner lists every bucket at start-up to check it exists, so it gets bucket-level read
  # (legacyBucketReader: list, no object reads) where it only writes.
  scanner_bucket_roles = {
    incoming-objects   = { bucket = google_storage_bucket.incoming.name, role = "roles/storage.objectUser" } # read + delete (move)
    clean-write        = { bucket = google_storage_bucket.clean.name, role = "roles/storage.objectCreator" }
    clean-list         = { bucket = google_storage_bucket.clean.name, role = "roles/storage.legacyBucketReader" }
    quarantine-write   = { bucket = google_storage_bucket.quarantine.name, role = "roles/storage.objectCreator" }
    quarantine-list    = { bucket = google_storage_bucket.quarantine.name, role = "roles/storage.legacyBucketReader" }
    cvd-mirror-objects = { bucket = google_storage_bucket.cvd_mirror.name, role = "roles/storage.objectUser" }
  }
}

resource "google_storage_bucket_iam_member" "scanner" {
  for_each = local.scanner_bucket_roles

  bucket = each.value.bucket
  role   = each.value.role
  member = google_service_account.scanner.member
}

# The scanner publishes scan counters (clean, infected, ignored) as custom metrics.
resource "google_project_iam_member" "scanner_metrics" {
  project = data.google_client_config.this.project
  role    = "roles/monitoring.metricWriter"
  member  = google_service_account.scanner.member
}

# --- Processor: reads clean objects, calls Document AI, writes results -----------------------------------
resource "google_service_account" "processor" {
  account_id   = "${local.sa_prefix}-processor"
  display_name = "${local.name} file processor"
}

resource "google_storage_bucket_iam_member" "processor_clean" {
  bucket = google_storage_bucket.clean.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.processor.member
}

# Document AI has no per-processor IAM resource in Terraform; apiUser only lets it process documents.
resource "google_project_iam_member" "processor_documentai" {
  project = data.google_client_config.this.project
  role    = "roles/documentai.apiUser"
  member  = google_service_account.processor.member
}

resource "google_project_iam_member" "processor_firestore" {
  project = data.google_client_config.this.project
  role    = "roles/datastore.user"
  member  = google_service_account.processor.member

  condition {
    title       = "only-${google_firestore_database.files.name}"
    description = "Limits the grant to the files database of this stack."
    expression  = "resource.name == \"projects/${data.google_client_config.this.project}/databases/${google_firestore_database.files.name}\""
  }
}

# --- Event delivery: one identity per trigger, each allowed to invoke one service ----------------------
resource "google_service_account" "scan_trigger" {
  account_id   = "${local.sa_prefix}-scan-trg"
  display_name = "${local.name} scan trigger and signature refresh"
}

resource "google_service_account" "process_trigger" {
  account_id   = "${local.sa_prefix}-proc-trg"
  display_name = "${local.name} processing trigger"
}

resource "google_cloud_run_v2_service_iam_member" "scan_trigger_invokes_scanner" {
  name     = google_cloud_run_v2_service.scanner.name
  location = google_cloud_run_v2_service.scanner.location
  role     = "roles/run.invoker"
  member   = google_service_account.scan_trigger.member
}

resource "google_project_iam_member" "trigger_event_receiver" {
  for_each = {
    scan    = google_service_account.scan_trigger.member
    process = google_service_account.process_trigger.member
  }

  project = data.google_client_config.this.project
  role    = "roles/eventarc.eventReceiver"
  member  = each.value
}

# Cloud Storage publishes object events to the Pub/Sub topics behind Eventarc.
resource "google_project_iam_member" "gcs_pubsub_publisher" {
  project = data.google_client_config.this.project
  role    = "roles/pubsub.publisher"
  member  = "serviceAccount:${data.google_storage_project_service_account.this.email_address}"
}

# --- Cloud Build identity for the functions -------------------------------------------------------------
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} file-processing build"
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
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.writer"
  member     = google_service_account.build.member
}
