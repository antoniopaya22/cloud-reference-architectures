# Job queue: a topic the API and the scheduler publish to, and one push subscription that delivers each
# message to the worker. Whatever keeps failing goes to a dead-letter topic after N delivery attempts.
resource "google_pubsub_topic" "jobs" {
  name         = "${local.name}-jobs"
  kms_key_name = google_kms_crypto_key.stack.id

  message_storage_policy {
    allowed_persistence_regions = [var.region]
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

resource "google_pubsub_topic" "dead_letter" {
  name         = "${local.name}-jobs-dlq"
  kms_key_name = google_kms_crypto_key.stack.id

  message_storage_policy {
    allowed_persistence_regions = [var.region]
  }

  depends_on = [google_kms_crypto_key_iam_member.service_agents]
}

# Push to the worker's Cloud Run URL with an OIDC token from a dedicated identity. A 2xx response acks
# the message; anything else (or no answer within the ack deadline) is retried with exponential back-off.
resource "google_pubsub_subscription" "worker" {
  name                 = "${local.name}-jobs-worker"
  topic                = google_pubsub_topic.jobs.id
  ack_deadline_seconds = var.job_timeout_seconds # the worker's timeout is the same value

  push_config {
    push_endpoint = google_cloudfunctions2_function.worker.service_config[0].uri

    oidc_token {
      service_account_email = google_service_account.push.email
    }
  }

  retry_policy {
    minimum_backoff = "${var.retry_min_backoff_seconds}s"
    maximum_backoff = "${var.retry_max_backoff_seconds}s"
  }

  dead_letter_policy {
    dead_letter_topic     = google_pubsub_topic.dead_letter.id
    max_delivery_attempts = var.max_delivery_attempts
  }

  expiration_policy {
    ttl = "" # never expire, even with no traffic for 31 days
  }

  depends_on = [
    google_pubsub_topic_iam_member.dead_letter_publish,
    google_cloud_run_v2_service_iam_member.push_invokes_worker,
  ]
}

# A topic without subscriptions drops what it receives: this one keeps dead letters for inspection
# and replay (pull them, fix the cause, publish them again to the jobs topic).
resource "google_pubsub_subscription" "dead_letter" {
  name                       = "${local.name}-jobs-dlq"
  topic                      = google_pubsub_topic.dead_letter.id
  ack_deadline_seconds       = 60
  message_retention_duration = "${var.dead_letter_retention_days * 86400}s"

  expiration_policy {
    ttl = ""
  }
}

# Dead-lettering is done by the Pub/Sub service agent: it publishes to the dead-letter topic and acks
# the original message on the source subscription. Both grants are scoped to those two resources.
resource "google_pubsub_topic_iam_member" "dead_letter_publish" {
  topic  = google_pubsub_topic.dead_letter.id
  role   = "roles/pubsub.publisher"
  member = local.pubsub_agent
}

resource "google_pubsub_subscription_iam_member" "dead_letter_ack" {
  subscription = google_pubsub_subscription.worker.id
  role         = "roles/pubsub.subscriber"
  member       = local.pubsub_agent
}
