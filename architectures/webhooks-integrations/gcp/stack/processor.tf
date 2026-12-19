# The idempotent processor: a Cloud Run function (2nd gen) reached by authenticated Pub/Sub push. Terraform
# uploads src/processor and Cloud Build builds it with a dedicated identity, so there is no container pipeline.

locals {
  # Function timeout = subscription ack deadline. It covers TARGET_MAX_ATTEMPTS calls of
  # TARGET_TIMEOUT_SECONDS each plus the back-off between them.
  processor_timeout = 60
}

data "archive_file" "processor" {
  type        = "zip"
  source_dir  = "${path.module}/../src/processor"
  output_path = "${path.module}/.build/processor.zip"
  excludes    = ["__pycache__"]
}

# Source archives for Cloud Build; old ones expire, the current one is referenced by the function.
resource "google_storage_bucket" "source" {
  name                        = "${local.name}-fn-src-${local.suffix}"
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

resource "google_storage_bucket_object" "processor" {
  name   = "processor-${data.archive_file.processor.output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = data.archive_file.processor.output_path
}

# Built images of the function, in a repository of the stack so the build identity can be scoped to it.
resource "google_artifact_registry_repository" "functions" {
  repository_id = "${local.name}-functions"
  location      = var.region
  format        = "DOCKER"
  description   = "Images built by Cloud Functions for ${local.name}."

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

  # checkov:skip=CKV_GCP_84:Holds the function image (code, no data); CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}

resource "google_cloudfunctions2_function" "processor" {
  name        = "${local.name}-processor"
  location    = var.region
  description = "Webhook processor (${local.name}): idempotent on (provider, event_id), protected outbound calls."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.functions.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.processor.name
      }
    }
  }

  service_config {
    available_memory   = var.processor_memory
    min_instance_count = 0
    # One message per instance and a cap on instances: the pace at which the third-party API is called.
    max_instance_count               = var.processor_max_instances
    max_instance_request_concurrency = 1
    timeout_seconds                  = local.processor_timeout
    # Pub/Sub push from this project counts as internal traffic; nothing else can reach it.
    ingress_settings               = "ALLOW_INTERNAL_ONLY"
    all_traffic_on_latest_revision = true
    service_account_email          = google_service_account.processor.email

    environment_variables = {
      FIRESTORE_DATABASE        = google_firestore_database.inbox.name
      INBOX_COLLECTION          = local.inbox_collection
      TARGET_URL                = var.target_url
      TARGET_TIMEOUT_SECONDS    = tostring(var.target_timeout_seconds)
      TARGET_MAX_ATTEMPTS       = tostring(var.target_max_attempts)
      BREAKER_FAILURE_THRESHOLD = "5"
      BREAKER_COOLDOWN_SECONDS  = "60"
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
    google_project_iam_member.inbox_users,
  ]
}
