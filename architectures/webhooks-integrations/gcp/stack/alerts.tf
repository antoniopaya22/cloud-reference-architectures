# Alerts: anything in the dead-letter queue, a processor falling behind, and a receiver failing to store or
# enqueue (providers are retrying, and will eventually give up).
resource "google_monitoring_notification_channel" "email" {
  count = var.alert_email == "" ? 0 : 1

  display_name = "${local.name} webhooks alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }

  depends_on = [google_project_service.apis]
}

locals {
  alert_channels = google_monitoring_notification_channel.email[*].id
}

resource "google_monitoring_alert_policy" "dlq" {
  display_name          = "${local.name} webhooks: events in the dead-letter queue"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.alert_channels

  conditions {
    display_name = "${google_pubsub_subscription.dlq_hold.name} has undelivered messages"
    condition_threshold {
      filter          = "resource.type = \"pubsub_subscription\" AND resource.labels.subscription_id = \"${google_pubsub_subscription.dlq_hold.name}\" AND metric.type = \"pubsub.googleapis.com/subscription/num_undelivered_messages\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"

      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "Webhook events the processor failed ${var.max_delivery_attempts} times are in `${google_pubsub_subscription.dlq_hold.name}`; the raw events are still in the inbox. Fix the cause, then republish the messages to `${google_pubsub_topic.webhooks.name}` (see the README): the processor skips events already processed."
  }

  alert_strategy {
    auto_close = "1800s"
  }
}

resource "google_monitoring_alert_policy" "lag" {
  display_name          = "${local.name} webhooks: processor is falling behind"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = local.alert_channels

  conditions {
    display_name = "oldest unacknowledged message older than ${var.lag_alert_seconds}s"
    condition_threshold {
      filter          = "resource.type = \"pubsub_subscription\" AND resource.labels.subscription_id = \"${google_pubsub_subscription.processor.name}\" AND metric.type = \"pubsub.googleapis.com/subscription/oldest_unacked_message_age\""
      comparison      = "COMPARISON_GT"
      threshold_value = var.lag_alert_seconds
      duration        = "300s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }
    }
  }

  alert_strategy {
    auto_close = "1800s"
  }
}

resource "google_monitoring_alert_policy" "receiver_errors" {
  display_name          = "${local.name} webhooks: receiver answers 5xx"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.alert_channels

  conditions {
    display_name = "5xx responses of ${google_cloud_run_v2_service.receiver.name}"
    condition_threshold {
      filter          = "resource.type = \"cloud_run_revision\" AND resource.labels.service_name = \"${google_cloud_run_v2_service.receiver.name}\" AND metric.type = \"run.googleapis.com/request_count\" AND metric.labels.response_code_class = \"5xx\""
      comparison      = "COMPARISON_GT"
      threshold_value = 5
      duration        = "0s"

      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "The receiver could not store or enqueue webhooks. Providers retry, but only for a while: check the service's logs (Firestore, Pub/Sub or Secret Manager errors)."
  }

  alert_strategy {
    auto_close = "1800s"
  }
}
