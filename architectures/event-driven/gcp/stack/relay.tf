# The outbox relay: a Cloud Run job that Cloud Scheduler starts every minute. Each execution takes
# unpublished rows with FOR UPDATE SKIP LOCKED, publishes them with ordering_key = order id, marks
# them published and commits. A crash between publish and commit publishes again: consumers deduplicate.
resource "google_cloud_run_v2_job" "relay" {
  name                = "${local.name}-relay"
  location            = var.region
  deletion_protection = var.deletion_protection

  template {
    task_count  = 1
    parallelism = 1

    template {
      service_account = google_service_account.relay.email
      max_retries     = 0      # the next tick is the retry
      timeout         = "120s" # longer than relay_poll_seconds plus one drain

      vpc_access {
        egress = "PRIVATE_RANGES_ONLY" # Cloud SQL through the VPC; Pub/Sub over Cloud Run's own path
        network_interfaces {
          network    = google_compute_network.main.id
          subnetwork = google_compute_subnetwork.run.id
        }
      }

      containers {
        image = var.relay_image

        resources {
          limits = {
            cpu    = "1"
            memory = "512Mi"
          }
        }

        env {
          name  = "DB_INSTANCE"
          value = google_sql_database_instance.main.connection_name
        }
        env {
          name  = "DB_NAME"
          value = google_sql_database.orders.name
        }
        env {
          name  = "DB_USER"
          value = google_sql_user.app["relay"].name
        }
        env {
          name  = "TOPIC"
          value = google_pubsub_topic.orders.id
        }
        env {
          name  = "POLL_SECONDS"
          value = tostring(var.relay_poll_seconds)
        }
        env {
          name  = "BATCH_SIZE"
          value = "100"
        }
      }
    }
  }

  lifecycle {
    # `gcloud run jobs deploy --source src/relay` builds and deploys the image; Terraform must not roll it back.
    ignore_changes = [
      template[0].template[0].containers[0].image,
      client,
      client_version,
    ]
  }

  depends_on = [
    google_project_iam_member.db_login,
    google_pubsub_topic_iam_member.relay_publishes,
  ]
}

resource "google_cloud_scheduler_job" "relay" {
  name             = "${local.name}-relay"
  region           = var.region
  description      = "Starts the outbox relay job."
  schedule         = var.relay_schedule
  time_zone        = "Etc/UTC"
  attempt_deadline = "30s"

  retry_config {
    retry_count = 0 # a missed tick is covered by the next one
  }

  http_target {
    http_method = "POST"
    uri         = "https://run.googleapis.com/v2/projects/${local.project_id}/locations/${var.region}/jobs/${google_cloud_run_v2_job.relay.name}:run"

    oauth_token {
      service_account_email = google_service_account.relay_scheduler.email
      scope                 = "https://www.googleapis.com/auth/cloud-platform"
    }
  }

  depends_on = [google_cloud_run_v2_job_iam_member.scheduler_runs_relay]
}
