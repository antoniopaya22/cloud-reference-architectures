data "archive_file" "src" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/src.zip"
  excludes    = ["__pycache__"]
}

# Source archives for Cloud Build; old ones expire, the current one is referenced by the functions.
resource "google_storage_bucket" "source" {
  name                        = "${local.name}-jobs-src-${local.suffix}"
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

resource "google_storage_bucket_object" "src" {
  name   = "src-${data.archive_file.src.output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = data.archive_file.src.output_path
}

# Built images of both functions, kept in a repository of the stack so the build identity can be scoped to it.
resource "google_artifact_registry_repository" "functions" {
  repository_id = "${local.name}-jobs"
  location      = var.region
  format        = "DOCKER"
  description   = "Images built by Cloud Functions for ${local.name} background jobs."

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

  # checkov:skip=CKV_GCP_84:Holds the function images (code, no data); CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}

# Producer: POST /jobs records the job as pending, publishes it and answers 202 with a status URL.
resource "google_cloudfunctions2_function" "api" {
  name        = "${local.name}-jobs-api"
  location    = var.region
  description = "Job producer and status API (${local.name})."

  build_config {
    runtime           = "python313"
    entry_point       = "api"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.functions.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.src.name
      }
    }
  }

  service_config {
    available_memory                 = "512Mi"
    available_cpu                    = "1"
    min_instance_count               = 0 # scales to zero
    max_instance_count               = var.api_max_instances
    max_instance_request_concurrency = 20
    timeout_seconds                  = 10
    ingress_settings                 = "ALLOW_ALL" # IAM decides who may call it (api_invoker_members)
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.api.email

    environment_variables = {
      FIRESTORE_DATABASE = google_firestore_database.jobs.name
      JOBS_TOPIC         = google_pubsub_topic.jobs.id
      RETENTION_DAYS     = tostring(var.results_retention_days)
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
  ]

  # checkov:skip=CKV_GCP_124:Callers outside the VPC need to reach the producer; there is no allUsers binding, only the IAM members in api_invoker_members may invoke it.
}

# Worker: an HTTP endpoint the push subscription calls, reachable only from inside the project
# (Pub/Sub push in the same project counts as internal traffic for Cloud Run ingress).
resource "google_cloudfunctions2_function" "worker" {
  name        = "${local.name}-jobs-worker"
  location    = var.region
  description = "Background job worker behind a Pub/Sub push subscription (${local.name})."

  build_config {
    runtime           = "python313"
    entry_point       = "worker"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.functions.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.src.name
      }
    }
  }

  service_config {
    available_memory                 = var.worker_memory
    available_cpu                    = var.worker_cpu
    min_instance_count               = var.worker_min_instances
    max_instance_count               = var.worker_max_instances
    max_instance_request_concurrency = var.worker_concurrency
    timeout_seconds                  = var.job_timeout_seconds # equal to the ack deadline: no redelivery while a job still runs
    ingress_settings                 = "ALLOW_INTERNAL_ONLY"
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.worker.email

    environment_variables = {
      FIRESTORE_DATABASE = google_firestore_database.jobs.name
      RESULTS_BUCKET     = google_storage_bucket.results.name
      RETENTION_DAYS     = tostring(var.results_retention_days)
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
  ]
}
