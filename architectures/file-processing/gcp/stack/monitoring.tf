# Alerts on the things that need a person: malware found, components failing, events piling up.
# Logs are the default Cloud Logging buckets; e-mail notifications only when alert_email is set.
resource "google_monitoring_notification_channel" "email" {
  count = var.alert_email == null ? 0 : 1

  display_name = "${local.name} file-processing alerts"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

locals {
  notification_channels = google_monitoring_notification_channel.email[*].id

  log_metrics = {
    infected = {
      description = "Files the scanner moved to quarantine."
      filter      = "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"${google_cloud_run_v2_service.scanner.name}\" AND jsonPayload.scanStatus.status=\"infected\""
    }
    scanner-errors = {
      description = "Errors logged by the malware scanner (scan failures, files it could not move)."
      filter      = "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"${google_cloud_run_v2_service.scanner.name}\" AND severity>=ERROR"
    }
    processor-errors = {
      description = "Errors logged by the processor (OCR or database failures, retried events)."
      filter      = "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"${google_cloudfunctions2_function.processor.name}\" AND severity>=ERROR"
    }
  }
}

resource "google_logging_metric" "this" {
  for_each = local.log_metrics

  name        = "${local.name}-fp-${each.key}"
  description = each.value.description
  filter      = each.value.filter

  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
    unit        = "1"
  }
}

resource "google_monitoring_alert_policy" "log_metric" {
  for_each = local.log_metrics

  display_name          = "${local.name} file-processing: ${each.key}"
  combiner              = "OR"
  severity              = each.key == "infected" ? "WARNING" : "ERROR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "${each.key} > 0"

    condition_threshold {
      filter          = "resource.type = \"cloud_run_revision\" AND metric.type = \"logging.googleapis.com/user/${google_logging_metric.this[each.key].name}\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"

      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_SUM"
      }

      trigger {
        count = 1
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "${each.value.description} Check the logs of the service and the status of the affected files in Firestore database `${google_firestore_database.files.name}`."
  }
}

# Events Eventarc could not deliver (scanner down, processor failing) stay in its Pub/Sub subscriptions.
resource "google_monitoring_alert_policy" "undelivered_events" {
  display_name          = "${local.name} file-processing: undelivered events"
  combiner              = "OR"
  severity              = "ERROR"
  notification_channels = local.notification_channels

  conditions {
    display_name = "oldest unacknowledged event older than ${var.event_age_alert_seconds}s"

    condition_threshold {
      filter          = "resource.type = \"pubsub_subscription\" AND metric.type = \"pubsub.googleapis.com/subscription/oldest_unacked_message_age\" AND resource.label.subscription_id = monitoring.regex.full_match(\"eventarc-${var.region}-${local.name}-.*\")"
      comparison      = "COMPARISON_GT"
      threshold_value = var.event_age_alert_seconds
      duration        = "300s"

      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MAX"
      }

      trigger {
        count = 1
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "Eventarc has events it cannot deliver to the scanner or the processor. Uploads are waiting: check both services."
  }
}
