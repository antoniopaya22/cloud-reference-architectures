# Cloud Run functions (2nd gen) for the orders service and the two coded consumers. Terraform uploads
# src/<function> and Cloud Build builds it with a dedicated identity, so there is no container pipeline.

locals {
  functions = setunion(["orders"], local.function_consumers)
}

data "archive_file" "fn" {
  for_each = local.functions

  type        = "zip"
  source_dir  = "${path.module}/../src/${each.key}"
  output_path = "${path.module}/.build/${each.key}.zip"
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

resource "google_storage_bucket_object" "fn" {
  for_each = local.functions

  name   = "${each.key}-${data.archive_file.fn[each.key].output_md5}.zip"
  bucket = google_storage_bucket.source.name
  source = data.archive_file.fn[each.key].output_path
}

# Built images of the functions, in a repository of the stack so the build identity can be scoped to it.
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

  # checkov:skip=CKV_GCP_84:Holds function images (code, no data); CMEK here needs the Artifact Registry service agent, which only gcloud beta can create.
}

# --- orders: the producer ------------------------------------------------------------------------------

resource "google_cloudfunctions2_function" "orders" {
  name        = "${local.name}-orders"
  location    = var.region
  description = "Orders service: writes the order and its outbox event in one transaction."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.functions.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.fn["orders"].name
      }
    }
  }

  service_config {
    available_memory                 = "512Mi"
    available_cpu                    = "1"
    min_instance_count               = 0
    max_instance_count               = var.orders_max_instances
    max_instance_request_concurrency = 10
    timeout_seconds                  = 30
    # Callers must hold roles/run.invoker (orders_invokers); nobody is allowed anonymously.
    ingress_settings               = "ALLOW_ALL"
    all_traffic_on_latest_revision = true
    service_account_email          = google_service_account.orders.email

    # Direct VPC egress (no connector to pay for): private ranges only, to reach Cloud SQL's private IP.
    direct_vpc_egress = "VPC_EGRESS_PRIVATE_RANGES_ONLY"
    direct_vpc_network_interface {
      network    = google_compute_network.main.id
      subnetwork = google_compute_subnetwork.run.id
    }

    environment_variables = {
      DB_INSTANCE = google_sql_database_instance.main.connection_name
      DB_NAME     = google_sql_database.orders.name
      DB_USER     = google_sql_user.app["orders"].name
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
    google_project_iam_member.db_login,
  ]

  # checkov:skip=CKV_GCP_124:Reachable on its URL so it can be tried, but only by identities in orders_invokers (IAM is checked on every request); put a load balancer in front for internal-only ingress.
}

# --- coded consumers: billing and notifications ---------------------------------------------------------

resource "google_cloudfunctions2_function" "consumer" {
  for_each = local.function_consumers

  name        = "${local.name}-${each.key}"
  location    = var.region
  description = "Consumer ${each.key}: Pub/Sub push, idempotent on the event id."

  build_config {
    runtime           = "python313"
    entry_point       = "handle"
    service_account   = google_service_account.build.id
    docker_repository = google_artifact_registry_repository.functions.id

    source {
      storage_source {
        bucket = google_storage_bucket.source.name
        object = google_storage_bucket_object.fn[each.key].name
      }
    }
  }

  service_config {
    available_memory                 = var.consumer_memory
    min_instance_count               = 0
    max_instance_count               = var.consumer_max_instances
    max_instance_request_concurrency = 1
    timeout_seconds                  = 60 # = subscription ack deadline
    # Pub/Sub push from this project counts as internal traffic; nothing else can reach it.
    ingress_settings               = "ALLOW_INTERNAL_ONLY"
    all_traffic_on_latest_revision = true
    service_account_email          = google_service_account.consumer[each.key].email

    environment_variables = merge(
      { FIRESTORE_DATABASE = google_firestore_database.consumer[each.key].name },
      each.key == "notifications" ? { EMAIL_SENDER = var.email_sender } : {},
    )

    dynamic "secret_environment_variables" {
      for_each = each.key == "notifications" && var.email_sender != "" ? [1] : []
      content {
        key        = "SENDGRID_API_KEY"
        project_id = local.project_id
        secret     = google_secret_manager_secret.email_api_key.secret_id
        version    = "latest"
      }
    }
  }

  depends_on = [
    google_project_iam_member.build_logs,
    google_storage_bucket_iam_member.build_source,
    google_artifact_registry_repository_iam_member.build_push,
    google_project_iam_member.consumer_firestore,
    google_secret_manager_secret_iam_member.notifications_reads_email_key,
  ]
}

# SendGrid API key for the notifications consumer. Terraform creates the secret, never its value:
#   printf '%s' "$SENDGRID_API_KEY" | gcloud secrets versions add <name> --data-file=-
resource "google_secret_manager_secret" "email_api_key" {
  secret_id = "${local.name}-sendgrid-api-key"

  replication {
    user_managed {
      replicas {
        location = var.region
      }
    }
  }

  depends_on = [google_project_service.apis]
}
