# ClamAV malware scanner from Google's reference architecture (GoogleCloudPlatform/docker-clamav-malware-scanner).
# The image is built from the upstream repository (see README); its configuration is CONFIG_JSON.
locals {
  scanner_config = jsonencode({
    buckets = [{
      unscanned   = google_storage_bucket.incoming.name
      clean       = google_storage_bucket.clean.name
      quarantined = google_storage_bucket.quarantine.name
    }]
    ClamCvdMirrorBucket   = google_storage_bucket.cvd_mirror.name
    fileExclusionPatterns = []
    ignoreZeroLengthFiles = false
    quarantine = {
      encryptedFiles         = true # password-protected PDFs cannot be scanned: treat them as infected
      fileExtensionAllowList = []   # object names carry no extension; the processor checks the real type
      fileExtensionDenyList  = []
    }
  })
}

resource "google_cloud_run_v2_service" "scanner" {
  name                = "${local.name}-scanner"
  location            = var.region
  ingress             = "INGRESS_TRAFFIC_INTERNAL_ONLY" # Eventarc and Cloud Scheduler only
  deletion_protection = var.deletion_protection

  template {
    service_account                  = google_service_account.scanner.email
    timeout                          = "300s"
    max_instance_request_concurrency = 20

    scaling {
      min_instance_count = var.scanner_min_instances # clamd takes minutes to start: keep one warm
      max_instance_count = var.scanner_max_instances
    }

    containers {
      image = var.scanner_image

      resources {
        limits = {
          cpu    = "1"
          memory = var.scanner_memory # clamd holds the signature databases in memory (~2 GB and growing)
        }
        cpu_idle          = false # freshclam and clamd keep running between requests
        startup_cpu_boost = true
      }

      env {
        name  = "CONFIG_JSON"
        value = local.scanner_config
      }

      # clamd needs a couple of minutes to load the signatures before /ready answers.
      startup_probe {
        initial_delay_seconds = 90
        failure_threshold     = 15
        period_seconds        = 10
        timeout_seconds       = 1
        http_get {
          path = "/ready"
        }
      }

      liveness_probe {
        period_seconds    = 30
        failure_threshold = 3
        timeout_seconds   = 30
        http_get {
          path = "/ready"
        }
      }
    }
  }

  depends_on = [
    google_storage_bucket_iam_member.scanner,
    google_project_iam_member.scanner_metrics,
  ]
}

# Each new upload in "incoming" is pushed to the scanner.
resource "google_eventarc_trigger" "scan" {
  name            = "${local.name}-scan"
  location        = var.region # must match the bucket location
  service_account = google_service_account.scan_trigger.email

  matching_criteria {
    attribute = "type"
    value     = "google.cloud.storage.object.v1.finalized"
  }
  matching_criteria {
    attribute = "bucket"
    value     = google_storage_bucket.incoming.name
  }

  destination {
    cloud_run_service {
      service = google_cloud_run_v2_service.scanner.name
      region  = google_cloud_run_v2_service.scanner.location
    }
  }

  depends_on = [
    google_project_iam_member.gcs_pubsub_publisher,
    google_project_iam_member.trigger_event_receiver,
    google_cloud_run_v2_service_iam_member.scan_trigger_invokes_scanner,
  ]
}

# Refreshes the signature mirror every two hours (off the hour, to spread load on the ClamAV CDN).
resource "google_cloud_scheduler_job" "cvd_mirror_update" {
  name             = "${local.name}-cvd-mirror-update"
  region           = var.region
  schedule         = "17 */2 * * *"
  attempt_deadline = "320s"

  http_target {
    http_method = "POST"
    uri         = google_cloud_run_v2_service.scanner.uri
    body        = base64encode(jsonencode({ kind = "schedule#cvd_update" }))
    headers = {
      "Content-Type" = "application/json"
    }
    oidc_token {
      service_account_email = google_service_account.scan_trigger.email
      audience              = google_cloud_run_v2_service.scanner.uri
    }
  }

  depends_on = [google_project_service.apis]
}
