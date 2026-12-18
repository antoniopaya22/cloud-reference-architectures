# Alerts: anything in a dead-letter queue, a consumer falling behind, and a failed relay execution.
resource "google_monitoring_notification_channel" "email" {
  count = var.alert_email == "" ? 0 : 1

  display_name = "${local.name} event-driven alerts"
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
  for_each = local.consumers

  display_name          = "${local.name} ${each.key}: messages in the dead-letter queue"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.alert_channels

  conditions {
    display_name = "${google_pubsub_subscription.dlq_hold[each.key].name} has undelivered messages"
    condition_threshold {
      filter          = "resource.type = \"pubsub_subscription\" AND resource.labels.subscription_id = \"${google_pubsub_subscription.dlq_hold[each.key].name}\" AND metric.type = \"pubsub.googleapis.com/subscription/num_undelivered_messages\""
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
    content   = "Events the ${each.key} consumer failed ${var.max_delivery_attempts} times are in `${google_pubsub_subscription.dlq_hold[each.key].name}`. Inspect them with `gcloud pubsub subscriptions pull`, fix the consumer, then republish them to the main topic (the consumer deduplicates on `id`)."
  }

  alert_strategy {
    auto_close = "1800s"
  }
}

resource "google_monitoring_alert_policy" "lag" {
  for_each = local.consumers

  display_name          = "${local.name} ${each.key}: consumer is falling behind"
  combiner              = "OR"
  severity              = "WARNING"
  notification_channels = local.alert_channels

  conditions {
    display_name = "oldest unacknowledged message older than ${var.lag_alert_seconds}s"
    condition_threshold {
      filter          = "resource.type = \"pubsub_subscription\" AND resource.labels.subscription_id = \"${local.consumer_subscriptions[each.key].name}\" AND metric.type = \"pubsub.googleapis.com/subscription/oldest_unacked_message_age\""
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

resource "google_monitoring_alert_policy" "relay_failed" {
  display_name          = "${local.name} relay: execution failed"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.alert_channels

  conditions {
    display_name = "failed executions of ${google_cloud_run_v2_job.relay.name}"
    condition_threshold {
      filter          = "resource.type = \"cloud_run_job\" AND resource.labels.job_name = \"${google_cloud_run_v2_job.relay.name}\" AND metric.type = \"run.googleapis.com/job/completed_execution_count\" AND metric.labels.result = \"failed\""
      comparison      = "COMPARISON_GT"
      threshold_value = 2 # one failed tick is noise (e.g. a database restart); three in ten minutes is not
      duration        = "0s"

      aggregations {
        alignment_period   = "600s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "The outbox is not being drained: events are safe in PostgreSQL but not published. Check the job's logs."
  }

  alert_strategy {
    auto_close = "1800s"
  }
}
