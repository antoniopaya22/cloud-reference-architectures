# The contact form: a Cloud Run function behind the load balancer on /api/*.

data "archive_file" "form" {
  type        = "zip"
  source_dir  = "${path.module}/../src"
  output_path = "${path.module}/.build/form.zip"
  excludes    = ["__pycache__"]
}

# Source archives for Cloud Build; old ones expire, the current one is referenced by the function.
resource "google_storage_bucket" "source" {
  name                        = "${local.name}-form-src-${local.suffix}"
  location                    = local.region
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

  # checkov:skip=CKV_GCP_62:Holds build inputs only; object access is recorded by Cloud Audit Logs (enable Data Access logs for storage if you need reads).
}

resource "google_storage_bucket_object" "form" {
  name   = "form-${data.archive_file.form.output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = data.archive_file.form.output_path
}

# Built images of the function, kept in a repository of the stack so the build identity can be scoped to it.
resource "google_artifact_registry_repository" "form" {
  repository_id = "${local.name}-form"
  location      = local.region
  format        = "DOCKER"
  description   = "Images built by Cloud Run functions for ${local.name}-form."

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

  # checkov:skip=CKV_GCP_84:Holds the function image (code, no data); CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}

resource "google_cloudfunctions2_function" "form" {
  name        = "${local.name}-form"
  location    = local.region
  description = "Contact form of the ${local.name} static site."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.form.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.form.name
      }
    }
  }

  service_config {
    available_memory                 = var.function_memory
    min_instance_count               = 0 # scales to zero
    max_instance_count               = var.function_max_instances
    max_instance_request_concurrency = 1
    timeout_seconds                  = 10
    ingress_settings                 = "ALLOW_INTERNAL_AND_GCLB" # only the load balancer (and this project's VPCs)
    all_traffic_on_latest_revision   = true
    service_account_email            = google_service_account.form.email

    # Names and settings only.
    environment_variables = {
      SUBMISSIONS_BUCKET   = google_storage_bucket.submissions.name
      CHALLENGE_MAX_NUMBER = tostring(var.challenge_max_number)
      ALLOWED_ORIGINS      = join(",", local.allowed_origins)
    }

    # Resolved from Secret Manager by the platform, with the function's identity, when an instance starts.
    secret_environment_variables {
      key        = "HMAC_KEY"
      project_id = local.project_id
      secret     = google_secret_manager_secret.hmac.secret_id
      version    = "latest"
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
    google_secret_manager_secret_version.hmac,
    google_secret_manager_secret_iam_member.form_reads_hmac,
  ]
}

# The browser cannot present a Google identity, so anyone may invoke the function; ingress
# ALLOW_INTERNAL_AND_GCLB is what keeps the internet out of its own URL.
resource "google_cloud_run_service_iam_member" "form_invoker" {
  location = google_cloudfunctions2_function.form.location
  service  = google_cloudfunctions2_function.form.name
  role     = "roles/run.invoker"
  member   = "allUsers"

  # checkov:skip=CKV_GCP_102:Visitors' browsers cannot present a Google identity; ingress ALLOW_INTERNAL_AND_GCLB limits callers to the load balancer (behind Cloud Armor) and this project's VPCs.
}

# Serverless NEG: how the load balancer reaches the function's Cloud Run service.
resource "google_compute_region_network_endpoint_group" "form" {
  name                  = "${local.name}-form"
  region                = local.region
  network_endpoint_type = "SERVERLESS"

  cloud_run {
    service = google_cloudfunctions2_function.form.name
  }
}

resource "google_compute_backend_service" "form" {
  name                    = "${local.name}-form"
  load_balancing_scheme   = "EXTERNAL_MANAGED"
  protocol                = "HTTPS"
  security_policy         = google_compute_security_policy.form.id
  custom_response_headers = local.security_headers

  backend {
    group = google_compute_region_network_endpoint_group.form.id
  }

  log_config {
    enable      = true
    sample_rate = 1.0
  }
}

# --- the one secret ---------------------------------------------------------------
# HMAC key that signs the bot-check challenges. Generated ephemerally and written with a write-only
# argument: it never reaches the plan or the state. Bump hmac_secret_version to rotate it.
resource "google_secret_manager_secret" "hmac" {
  secret_id = "${local.name}-form-hmac-key"

  replication {
    auto {}
  }
}

ephemeral "random_password" "hmac" {
  length  = 64
  special = false
}

resource "google_secret_manager_secret_version" "hmac" {
  secret                 = google_secret_manager_secret.hmac.id
  secret_data_wo         = ephemeral.random_password.hmac.result
  secret_data_wo_version = var.hmac_secret_version
}

# --- submissions ------------------------------------------------------------------
# One JSON object per accepted form, deleted after the retention period. The function can only create
# objects (and only new ones: the write is conditional), never read or list them.
resource "google_storage_bucket" "submissions" {
  name                        = "${local.name}-submissions-${local.suffix}"
  location                    = local.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = !var.deletion_protection

  lifecycle_rule {
    condition {
      age = var.submission_retention_days
    }
    action {
      type = "Delete"
    }
  }

  # checkov:skip=CKV_GCP_62:Object access is recorded by Cloud Audit Logs (enable Data Access logs for storage); usage logs to another bucket add little.
  # checkov:skip=CKV_GCP_78:Objects are created once and never overwritten (if_generation_match=0); versions would keep expired personal data around.
}
