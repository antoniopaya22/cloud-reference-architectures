data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/api.zip"
  excludes    = ["__pycache__"]
}

# Source archives for Cloud Build; old ones expire, the current one is referenced by the function.
resource "google_storage_bucket" "source" {
  name                        = "${local.name}-api-src-${local.suffix}"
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

resource "google_storage_bucket_object" "api" {
  name   = "api-${data.archive_file.api.output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = data.archive_file.api.output_path
}

# Built images of the function, kept in a repository of the stack so the build identity can be scoped to it.
resource "google_artifact_registry_repository" "api" {
  repository_id = "${local.name}-api"
  location      = var.region
  format        = "DOCKER"
  description   = "Images built by Cloud Functions for ${local.name}-api."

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

resource "google_cloudfunctions2_function" "api" {
  name        = "${local.name}-api"
  location    = var.region
  description = "Items API (${local.name})."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.api.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.api.name
      }
    }
  }

  service_config {
    available_memory                 = var.function_memory
    available_cpu                    = var.function_cpu
    min_instance_count               = 0 # scales to zero
    max_instance_count               = var.function_max_instances
    max_instance_request_concurrency = var.function_concurrency
    timeout_seconds                  = 10
    ingress_settings                 = "ALLOW_ALL"
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.api.email

    environment_variables = {
      FIRESTORE_DATABASE = google_firestore_database.items.name
      ALLOWED_ORIGINS    = join(",", var.cors_allowed_origins)
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
  ]

  # checkov:skip=CKV_GCP_124:The function is the public entry point of this case (no gateway or load balancer in front, see README).
}
