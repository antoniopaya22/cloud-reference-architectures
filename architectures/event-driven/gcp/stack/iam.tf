# One identity per component, each with only what it uses. Project-level roles carry a condition
# that narrows them to this stack's resource; everything else is granted on the resource itself.

locals {
  # Short forms keep service account ids within 30 characters.
  sa_piece = { billing = "billing", notifications = "notify" }

  db_resource = "projects/${local.project_id}/instances/${google_sql_database_instance.main.name}"
}

resource "google_service_account" "orders" {
  account_id   = "${local.sa_prefix}-orders"
  display_name = "${local.name} orders service: writes orders and outbox rows"
}

resource "google_service_account" "relay" {
  account_id   = "${local.sa_prefix}-relay"
  display_name = "${local.name} outbox relay: reads the outbox, publishes to the topic"
}

resource "google_service_account" "relay_scheduler" {
  account_id   = "${local.sa_prefix}-relay-sched"
  display_name = "${local.name} Cloud Scheduler: starts the relay job"
}

resource "google_service_account" "consumer" {
  for_each = local.function_consumers

  account_id   = "${local.sa_prefix}-${local.sa_piece[each.key]}"
  display_name = "${local.name} ${each.key} consumer runtime"
}

# Separate from the runtime identity: it can only invoke its consumer, nothing else.
resource "google_service_account" "push" {
  for_each = local.function_consumers

  account_id   = "${local.sa_prefix}-${local.sa_piece[each.key]}-push"
  display_name = "${local.name} Pub/Sub push identity for ${each.key}"
}

resource "google_service_account" "analytics" {
  account_id   = "${local.sa_prefix}-analytics"
  display_name = "${local.name} analytics: BigQuery subscription writer"
}

# Cloud Build identity for the functions. Without it, builds run as the default compute service account.
resource "google_service_account" "build" {
  account_id   = "${local.sa_prefix}-build"
  display_name = "${local.name} function builds"
}

# --- orders and relay: IAM login to this Cloud SQL instance only ---------------------------------------

resource "google_project_iam_member" "db_login" {
  for_each = {
    for pair in setproduct(["orders", "relay"], ["roles/cloudsql.client", "roles/cloudsql.instanceUser"]) :
    "${pair[0]}-${trimprefix(pair[1], "roles/cloudsql.")}" => { who = pair[0], role = pair[1] }
  }

  project = local.project_id
  role    = each.value.role
  member  = each.value.who == "orders" ? "serviceAccount:${google_service_account.orders.email}" : "serviceAccount:${google_service_account.relay.email}"

  condition {
    title      = "only-${google_sql_database_instance.main.name}"
    expression = "resource.name == \"${local.db_resource}\" && resource.type == \"sqladmin.googleapis.com/Instance\""
  }
}

resource "google_pubsub_topic_iam_member" "relay_publishes" {
  topic  = google_pubsub_topic.orders.id
  role   = "roles/pubsub.publisher"
  member = "serviceAccount:${google_service_account.relay.email}"
}

resource "google_cloud_run_v2_job_iam_member" "scheduler_runs_relay" {
  name     = google_cloud_run_v2_job.relay.name
  location = google_cloud_run_v2_job.relay.location
  role     = "roles/run.invoker" # includes run.jobs.run on this job only
  member   = "serviceAccount:${google_service_account.relay_scheduler.email}"
}

resource "google_cloud_run_v2_service_iam_member" "orders_invokers" {
  for_each = toset(var.orders_invokers)

  name     = google_cloudfunctions2_function.orders.name
  location = google_cloudfunctions2_function.orders.location
  role     = "roles/run.invoker"
  member   = each.value
}

# --- consumers ---------------------------------------------------------------------------------------

resource "google_project_iam_member" "consumer_firestore" {
  for_each = local.function_consumers

  project = local.project_id
  role    = "roles/datastore.user"
  member  = "serviceAccount:${google_service_account.consumer[each.key].email}"

  condition {
    title       = "only-${google_firestore_database.consumer[each.key].name}"
    description = "Limits the grant to this consumer's own database."
    expression  = "resource.name == \"projects/${local.project_id}/databases/${google_firestore_database.consumer[each.key].name}\""
  }
}

resource "google_cloud_run_v2_service_iam_member" "push_invokes_consumer" {
  for_each = local.function_consumers

  name     = google_cloudfunctions2_function.consumer[each.key].name
  location = google_cloudfunctions2_function.consumer[each.key].location
  role     = "roles/run.invoker"
  member   = "serviceAccount:${google_service_account.push[each.key].email}"
}

resource "google_secret_manager_secret_iam_member" "notifications_reads_email_key" {
  secret_id = google_secret_manager_secret.email_api_key.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.consumer["notifications"].email}"
}

resource "google_bigquery_table_iam_member" "analytics_writes" {
  project    = local.project_id
  dataset_id = google_bigquery_dataset.analytics.dataset_id
  table_id   = google_bigquery_table.events.table_id
  role       = "roles/bigquery.dataEditor"
  member     = "serviceAccount:${google_service_account.analytics.email}"
}

# --- function builds ---------------------------------------------------------------------------------

resource "google_project_iam_member" "build_logs" {
  project = local.project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.build.email}"
}

resource "google_storage_bucket_iam_member" "build_source" {
  bucket = google_storage_bucket.source.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.build.email}"
}

resource "google_artifact_registry_repository_iam_member" "build_push" {
  location   = google_artifact_registry_repository.functions.location
  repository = google_artifact_registry_repository.functions.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.build.email}"
}
