# --- Event contract ------------------------------------------------------------------------------------
# The envelope every event uses. Pub/Sub validates each published message against it, and the BigQuery
# subscription maps its fields to table columns. `id` is the outbox event id: the dedup key of every consumer.
resource "google_pubsub_schema" "order_event" {
  name = "${local.name}-order-event"
  type = "AVRO"
  definition = jsonencode({
    type      = "record"
    name      = "OrderEvent"
    namespace = "com.example.orders"
    fields = [
      { name = "id", type = "string", doc = "Outbox event id (UUID). Stable across relay retries: consumers deduplicate on it." },
      { name = "type", type = "string", doc = "Event type, e.g. order.created." },
      { name = "version", type = "int", doc = "Schema version of `data` for this type. Breaking changes get a new version." },
      { name = "source", type = "string" },
      { name = "occurred_at", type = "string", doc = "RFC 3339 timestamp of the business fact." },
      { name = "key", type = "string", doc = "Ordering key: the order id." },
      {
        name = "data"
        type = {
          type = "record"
          name = "OrderCreated"
          fields = [
            { name = "order_id", type = "string" },
            { name = "customer_id", type = "string" },
            { name = "amount_cents", type = "long" },
            { name = "currency", type = "string" },
          ]
        }
      },
    ]
  })

  depends_on = [google_project_service.apis]
}

# --- Topic ---------------------------------------------------------------------------------------------

resource "google_pubsub_topic" "orders" {
  name         = "${local.name}-orders"
  kms_key_name = google_kms_crypto_key.stack.id

  # Kept so any subscription can seek back in time and reprocess (a consumer that was down or wrong).
  message_retention_duration = var.topic_retention == "" ? null : var.topic_retention

  schema_settings {
    schema   = google_pubsub_schema.order_event.id
    encoding = "JSON"
  }

  message_storage_policy {
    allowed_persistence_regions = [var.region]
    enforce_in_transit          = true
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

# --- Dead-letter topics: one per consumer ---------------------------------------------------------------
# A message one consumer cannot process lands in that consumer's DLQ; the others are not affected.
# Each DLQ topic has a subscription that just holds the messages (topics alone keep nothing).

resource "google_pubsub_topic" "dlq" {
  for_each = local.consumers

  name         = "${local.name}-${each.key}-dlq"
  kms_key_name = google_kms_crypto_key.stack.id

  message_storage_policy {
    allowed_persistence_regions = [var.region]
    enforce_in_transit          = true
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

resource "google_pubsub_subscription" "dlq_hold" {
  for_each = local.consumers

  name                       = "${local.name}-${each.key}-dlq-hold"
  topic                      = google_pubsub_topic.dlq[each.key].id
  message_retention_duration = "604800s" # 7 days, the maximum: alerts fire long before
  ack_deadline_seconds       = 60

  expiration_policy {
    ttl = "" # never expires for inactivity
  }
}

# --- Consumer subscriptions ------------------------------------------------------------------------------

# billing and notifications: push to their function with an OIDC token of a push-only identity.
resource "google_pubsub_subscription" "push" {
  for_each = local.function_consumers

  name  = "${local.name}-${each.key}"
  topic = google_pubsub_topic.orders.id

  # Filter at the bus: the consumer is not invoked (or billed) for event types it does not handle.
  filter = "attributes.type = \"order.created\""

  ack_deadline_seconds       = 60 # = function timeout
  message_retention_duration = "604800s"
  enable_message_ordering    = true # per order id (the relay publishes with ordering_key = order id)

  push_config {
    push_endpoint = google_cloudfunctions2_function.consumer[each.key].service_config[0].uri

    oidc_token {
      service_account_email = google_service_account.push[each.key].email
      audience              = google_cloudfunctions2_function.consumer[each.key].service_config[0].uri
    }
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.dlq[each.key].id
    max_delivery_attempts = var.max_delivery_attempts
  }

  retry_policy {
    minimum_backoff = "10s"
    maximum_backoff = "600s"
  }

  expiration_policy {
    ttl = ""
  }

  depends_on = [
    google_pubsub_topic_iam_member.agent_publishes_dlq,
    google_service_account_iam_member.agent_mints_tokens,
  ]
}

# analytics: no code. Pub/Sub writes each event into BigQuery using the topic schema.
resource "google_pubsub_subscription" "analytics" {
  name  = "${local.name}-analytics"
  topic = google_pubsub_topic.orders.id

  message_retention_duration = "604800s"

  bigquery_config {
    table                 = "${local.project_id}.${google_bigquery_dataset.analytics.dataset_id}.${google_bigquery_table.events.table_id}"
    use_topic_schema      = true
    write_metadata        = true # message_id, publish_time, attributes, subscription_name columns
    drop_unknown_fields   = true # fields added in a new schema revision do not fail the write
    service_account_email = google_service_account.analytics.email
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.dlq["analytics"].id
    max_delivery_attempts = var.max_delivery_attempts
  }

  expiration_policy {
    ttl = ""
  }

  depends_on = [
    google_bigquery_table_iam_member.analytics_writes,
    google_pubsub_topic_iam_member.agent_publishes_dlq,
    google_service_account_iam_member.agent_mints_tokens,
  ]
}

locals {
  consumer_subscriptions = merge(
    { for c, s in google_pubsub_subscription.push : c => s },
    { analytics = google_pubsub_subscription.analytics },
  )
}

# --- What the Pub/Sub service agent needs, and nothing more ----------------------------------------------

# Dead-lettering: publish to each DLQ topic and acknowledge the original on each consumer subscription.
resource "google_pubsub_topic_iam_member" "agent_publishes_dlq" {
  for_each = local.consumers

  topic  = google_pubsub_topic.dlq[each.key].id
  role   = "roles/pubsub.publisher"
  member = local.pubsub_agent
}

resource "google_pubsub_subscription_iam_member" "agent_acks_dead_letters" {
  for_each = local.consumers

  subscription = local.consumer_subscriptions[each.key].id
  role         = "roles/pubsub.subscriber"
  member       = local.pubsub_agent
}

# OIDC tokens for push, and BigQuery writes as the analytics identity: the agent acts as those accounts only.
resource "google_service_account_iam_member" "agent_mints_tokens" {
  for_each = merge(
    { for c in local.function_consumers : c => google_service_account.push[c].name },
    { analytics = google_service_account.analytics.name },
  )

  service_account_id = each.value
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.pubsub_agent
}
