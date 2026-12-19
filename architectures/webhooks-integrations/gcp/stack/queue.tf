# --- Queue: the topic the receiver publishes to -----------------------------------------------------------
# Messages are references {"provider", "event_id"}; the raw body stays in the inbox.

resource "google_pubsub_topic" "webhooks" {
  name         = "${local.name}-webhooks"
  kms_key_name = google_kms_crypto_key.stack.id

  # Kept so the subscription can seek back in time and reprocess (a processor that was wrong).
  message_retention_duration = var.topic_retention == "" ? null : var.topic_retention

  message_storage_policy {
    allowed_persistence_regions = [var.region]
    enforce_in_transit          = true
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

# --- Dead letters ------------------------------------------------------------------------------------------
# A topic keeps nothing by itself: the -hold subscription keeps dead-lettered messages for inspection and replay.

resource "google_pubsub_topic" "dlq" {
  name         = "${local.name}-webhooks-dlq"
  kms_key_name = google_kms_crypto_key.stack.id

  message_storage_policy {
    allowed_persistence_regions = [var.region]
    enforce_in_transit          = true
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

resource "google_pubsub_subscription" "dlq_hold" {
  name                       = "${local.name}-webhooks-dlq-hold"
  topic                      = google_pubsub_topic.dlq.id
  message_retention_duration = "604800s" # 7 days, the maximum: the alert fires long before
  ack_deadline_seconds       = 60

  expiration_policy {
    ttl = "" # never expires for inactivity
  }
}

# --- Processor subscription: authenticated push into the processor function -------------------------------

resource "google_pubsub_subscription" "processor" {
  name  = "${local.name}-processor"
  topic = google_pubsub_topic.webhooks.id

  ack_deadline_seconds       = local.processor_timeout
  message_retention_duration = "604800s"

  push_config {
    push_endpoint = google_cloudfunctions2_function.processor.service_config[0].uri

    oidc_token {
      service_account_email = google_service_account.push.email
      audience              = google_cloudfunctions2_function.processor.service_config[0].uri
    }
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.dlq.id
    max_delivery_attempts = var.max_delivery_attempts
  }

  # Back-off between redeliveries; it is also what spaces out retries while the third party is down.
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

# --- What the Pub/Sub service agent needs, and nothing more ------------------------------------------------

# Dead-lettering: publish to the DLQ topic and acknowledge the original on the processor subscription.
resource "google_pubsub_topic_iam_member" "agent_publishes_dlq" {
  topic  = google_pubsub_topic.dlq.id
  role   = "roles/pubsub.publisher"
  member = local.pubsub_agent
}

resource "google_pubsub_subscription_iam_member" "agent_acks_dead_letters" {
  subscription = google_pubsub_subscription.processor.id
  role         = "roles/pubsub.subscriber"
  member       = local.pubsub_agent
}

# OIDC tokens for push: the agent acts as the push identity only.
resource "google_service_account_iam_member" "agent_mints_tokens" {
  service_account_id = google_service_account.push.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = local.pubsub_agent
}
