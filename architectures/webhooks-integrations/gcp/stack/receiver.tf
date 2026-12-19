# The webhook receiver: a Cloud Run service. It verifies the signature, stores the raw event in the inbox,
# publishes a reference to the topic and answers 2xx. Terraform creates it with a placeholder image and ignores
# later image changes; `gcloud run deploy --source src/receiver` builds and deploys the code (see README).
resource "google_cloud_run_v2_service" "receiver" {
  name                = "${local.name}-receiver"
  location            = var.region
  description         = "Webhook receiver (${local.name}): verify, store, enqueue, 2xx."
  ingress             = "INGRESS_TRAFFIC_ALL" # the providers call it from the internet
  deletion_protection = var.deletion_protection

  template {
    service_account                  = google_service_account.receiver.email
    max_instance_request_concurrency = var.receiver_concurrency
    timeout                          = "10s" # providers give up after 10-30 s; the receiver needs milliseconds

    # Max instances × concurrency is the fuse: beyond it Cloud Run answers 429 and providers retry later.
    scaling {
      min_instance_count = var.receiver_min_instances
      max_instance_count = var.receiver_max_instances
    }

    containers {
      image = var.receiver_image

      resources {
        limits = {
          cpu    = "1"
          memory = "512Mi"
        }
        cpu_idle          = true
        startup_cpu_boost = true
      }

      # Names and limits only. The signing secrets are read at runtime from Secret Manager with the
      # service account's own identity, never passed as environment values.
      env {
        name = "SIGNING_SECRETS"
        value = jsonencode({
          for p in var.webhook_providers : p => google_secret_manager_secret.signing[p].id
        })
      }
      env {
        name  = "FIRESTORE_DATABASE"
        value = google_firestore_database.inbox.name
      }
      env {
        name  = "INBOX_COLLECTION"
        value = local.inbox_collection
      }
      env {
        name  = "INBOX_RETENTION_DAYS"
        value = tostring(var.inbox_retention_days)
      }
      env {
        name  = "TOPIC"
        value = google_pubsub_topic.webhooks.id
      }
      env {
        name  = "SIGNATURE_TOLERANCE_SECONDS"
        value = tostring(var.signature_tolerance_seconds)
      }
      env {
        name  = "MAX_BODY_BYTES"
        value = "262144"
      }
    }
  }

  lifecycle {
    # `gcloud run deploy --source src/receiver` deploys new images; Terraform must not roll them back.
    ignore_changes = [
      template[0].containers[0].image,
      client,
      client_version,
    ]
  }

  depends_on = [
    google_secret_manager_secret_iam_member.receiver_reads_signing_secret,
    google_pubsub_topic_iam_member.receiver_publishes,
    google_project_iam_member.inbox_users,
  ]
}

# Webhook providers cannot present a Google identity: the signature is the authentication, checked by the code.
resource "google_cloud_run_v2_service_iam_member" "receiver_public" {
  name     = google_cloud_run_v2_service.receiver.name
  location = google_cloud_run_v2_service.receiver.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}
