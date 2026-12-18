# The analytics consumer has no code: the BigQuery subscription (bus.tf) writes every event into this
# table, mapping the Avro fields of the topic schema to columns, plus the Pub/Sub metadata columns.
resource "google_bigquery_dataset" "analytics" {
  dataset_id                      = "${replace(local.name, "-", "_")}_analytics"
  location                        = var.region
  description                     = "Order events written by the ${local.name}-analytics subscription."
  delete_contents_on_destroy      = !var.deletion_protection
  default_partition_expiration_ms = var.analytics_partition_expiration_days == null ? null : var.analytics_partition_expiration_days * 86400000

  default_encryption_configuration {
    kms_key_name = google_kms_crypto_key.stack.id
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

resource "google_bigquery_table" "events" {
  dataset_id          = google_bigquery_dataset.analytics.dataset_id
  table_id            = "order_events"
  description         = "One row per delivery. Deduplicate on `id` (at-least-once: a relay retry writes the event twice)."
  deletion_protection = var.deletion_protection

  # checkov:skip=CKV_GCP_121:Deletion protection follows var.deletion_protection (on in prod, off in dev so the stack can be torn down).

  # Queries scan only the days they ask for: every query must filter on publish_time.
  require_partition_filter = true

  time_partitioning {
    type          = "DAY"
    field         = "publish_time"
    expiration_ms = var.analytics_partition_expiration_days == null ? null : var.analytics_partition_expiration_days * 86400000
  }

  clustering = ["type", "version"]

  encryption_configuration {
    kms_key_name = google_kms_crypto_key.stack.id
  }

  # Columns of the envelope (same names and types as the Pub/Sub schema) + write_metadata columns.
  schema = jsonencode([
    { name = "id", type = "STRING", mode = "REQUIRED" },
    { name = "type", type = "STRING", mode = "REQUIRED" },
    { name = "version", type = "INTEGER", mode = "REQUIRED" },
    { name = "source", type = "STRING", mode = "REQUIRED" },
    { name = "occurred_at", type = "STRING", mode = "REQUIRED" },
    { name = "key", type = "STRING", mode = "REQUIRED" },
    {
      name = "data", type = "RECORD", mode = "REQUIRED",
      fields = [
        { name = "order_id", type = "STRING", mode = "REQUIRED" },
        { name = "customer_id", type = "STRING", mode = "REQUIRED" },
        { name = "amount_cents", type = "INTEGER", mode = "REQUIRED" },
        { name = "currency", type = "STRING", mode = "REQUIRED" },
      ]
    },
    { name = "subscription_name", type = "STRING", mode = "NULLABLE" },
    { name = "message_id", type = "STRING", mode = "NULLABLE" },
    { name = "publish_time", type = "TIMESTAMP", mode = "NULLABLE" },
    { name = "attributes", type = "JSON", mode = "NULLABLE" },
  ])
}
