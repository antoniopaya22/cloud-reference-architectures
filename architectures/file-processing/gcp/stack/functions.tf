data "archive_file" "fn" {
  for_each = toset(["api", "processor"])

  type        = "zip"
  source_dir  = "${path.module}/../src/${each.key}"
  output_path = "${path.module}/.build/${each.key}.zip"
  excludes    = ["__pycache__"]
}

# Source archives for Cloud Build; old ones expire, the current ones are referenced by the functions.
resource "google_storage_bucket" "source" {
  name                        = "${local.name}-fp-src-${local.suffix}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true # holds only rebuildable archives

  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      age = 30
    }
    action {
      type = "Delete"
    }
  }

  encryption {
    default_kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]

  # checkov:skip=CKV_GCP_62:Holds build inputs only; object access is recorded by Cloud Audit Logs (enable Data Access logs for storage if you need reads).
}

resource "google_storage_bucket_object" "fn" {
  for_each = data.archive_file.fn

  name   = "${each.key}-${each.value.output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = each.value.output_path
}

# Images of the two functions and of the scanner, in a repository of the stack so the build identity can be
# scoped to it.
resource "google_artifact_registry_repository" "images" {
  repository_id = "${local.name}-file-processing"
  location      = var.region
  format        = "DOCKER"
  description   = "Function and scanner images for ${local.name} file-processing."

  cleanup_policies {
    id     = "keep-recent"
    action = "KEEP"
    most_recent_versions {
      keep_count = 5
    }
  }

  cleanup_policies {
    id     = "delete-old"
    action = "DELETE"
    condition {
      older_than = "2592000s"
    }
  }

  depends_on = [google_project_service.apis]

  # checkov:skip=CKV_GCP_84:Holds code images, no data; CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}

# API: issues V4 signed upload URLs and reports status. Never receives file bytes.
resource "google_cloudfunctions2_function" "api" {
  name        = "${local.name}-api"
  location    = var.region
  description = "Upload API: signed URLs and file status (${local.name})."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.images.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.fn["api"].name
      }
    }
  }

  service_config {
    available_memory                 = "512Mi"
    available_cpu                    = "1"
    min_instance_count               = 0
    max_instance_count               = var.api_max_instances
    max_instance_request_concurrency = 20
    timeout_seconds                  = 10
    ingress_settings                 = "ALLOW_ALL"
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.api.email

    environment_variables = {
      INCOMING_BUCKET    = google_storage_bucket.incoming.name
      FIRESTORE_DATABASE = google_firestore_database.files.name
      SIGNER_EMAIL       = google_service_account.api.email
      MAX_UPLOAD_BYTES   = tostring(local.max_upload_bytes)
      UPLOAD_URL_TTL     = tostring(var.upload_url_ttl_seconds)
      PENDING_TTL_HOURS  = tostring(var.pending_ttl_hours)
      AUTH_REQUIRED      = tostring(!var.allow_unauthenticated)
      ALLOWED_ORIGINS    = join(",", var.cors_allowed_origins)
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
  ]

  # checkov:skip=CKV_GCP_124:The API is the entry point of this case; Cloud Run IAM authenticates every caller unless allow_unauthenticated is set.
}

# Callers need roles/run.invoker on the API; only a demo opens it to everyone.
resource "google_cloud_run_v2_service_iam_member" "api_public" {
  count = var.allow_unauthenticated ? 1 : 0

  name     = google_cloudfunctions2_function.api.name
  location = google_cloudfunctions2_function.api.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}

resource "google_cloud_run_v2_service_iam_member" "api_invokers" {
  for_each = toset(var.api_invokers)

  name     = google_cloudfunctions2_function.api.name
  location = google_cloudfunctions2_function.api.location
  role     = "roles/run.invoker"
  member   = each.value
}

# Processor: runs only for objects that reached the clean bucket, i.e. after a clean verdict.
resource "google_cloudfunctions2_function" "processor" {
  name        = "${local.name}-processor"
  location    = var.region
  description = "OCR of scanned files with Document AI (${local.name})."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.images.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.fn["processor"].name
      }
    }
  }

  service_config {
    available_memory                 = var.processor_memory
    available_cpu                    = "1"
    min_instance_count               = 0
    max_instance_count               = var.processor_max_instances # fuse for Document AI quotas and the bill
    max_instance_request_concurrency = 1
    timeout_seconds                  = 300
    ingress_settings                 = "ALLOW_INTERNAL_ONLY" # Eventarc only
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.processor.email

    environment_variables = {
      FIRESTORE_DATABASE   = google_firestore_database.files.name
      DOCUMENTAI_PROCESSOR = google_document_ai_processor.ocr.id
      DOCUMENTAI_LOCATION  = var.documentai_location
      MAX_UPLOAD_BYTES     = tostring(local.max_upload_bytes)
      MAX_TEXT_CHARS       = "30000"
      CLEAN_BUCKET         = google_storage_bucket.clean.name
      QUARANTINE_BUCKET    = google_storage_bucket.quarantine.name
    }
  }

  event_trigger {
    trigger_region        = var.region
    event_type            = "google.cloud.storage.object.v1.finalized"
    retry_policy          = "RETRY_POLICY_RETRY" # transient errors are retried; the claim makes retries safe
    service_account_email = google_service_account.process_trigger.email

    event_filters {
      attribute = "bucket"
      value     = google_storage_bucket.clean.name
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
    google_project_iam_member.gcs_pubsub_publisher,
    google_project_iam_member.trigger_event_receiver,
  ]
}

# The processor's trigger may invoke the processor and nothing else.
resource "google_cloud_run_v2_service_iam_member" "process_trigger_invokes_processor" {
  name     = google_cloudfunctions2_function.processor.name
  location = google_cloudfunctions2_function.processor.location
  role     = "roles/run.invoker"
  member   = google_service_account.process_trigger.member
}

# Files the scanner quarantined: the processor marks them rejected from the event alone (it cannot read them).
resource "google_eventarc_trigger" "rejected" {
  name            = "${local.name}-rejected"
  location        = var.region # must match the bucket location
  service_account = google_service_account.process_trigger.email

  matching_criteria {
    attribute = "type"
    value     = "google.cloud.storage.object.v1.finalized"
  }
  matching_criteria {
    attribute = "bucket"
    value     = google_storage_bucket.quarantine.name
  }

  destination {
    cloud_run_service {
      service = google_cloudfunctions2_function.processor.name # the function's Cloud Run service
      region  = google_cloudfunctions2_function.processor.location
    }
  }

  depends_on = [
    google_project_iam_member.gcs_pubsub_publisher,
    google_project_iam_member.trigger_event_receiver,
    google_cloud_run_v2_service_iam_member.process_trigger_invokes_processor,
  ]
}
