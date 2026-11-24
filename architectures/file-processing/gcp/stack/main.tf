locals {
  name = "${var.project}-${var.environment}"

  # Bucket names are global: a short suffix derived from the GCP project keeps them unique and stable.
  suffix = substr(sha256("${data.google_client_config.this.project}/${local.name}"), 0, 6)

  # Service account ids are limited to 30 characters: 16 for the name plus the longest suffix ("-processor").
  sa_prefix = trimsuffix(substr(local.name, 0, 16), "-")

  # Document AI runs in the "eu" or "us" multi-region; its CMEK key must live in one fixed region of it.
  documentai_key_location = { eu = "europe-west4", us = "us-central1" }[var.documentai_location]

  max_upload_bytes = var.max_upload_mb * 1024 * 1024
}

data "google_client_config" "this" {}

data "google_project" "this" {}

# APIs the stack uses. They stay enabled on destroy: other stacks in the project may rely on them.
resource "google_project_service" "apis" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudfunctions.googleapis.com",
    "cloudkms.googleapis.com",
    "cloudscheduler.googleapis.com",
    "documentai.googleapis.com",
    "eventarc.googleapis.com",
    "firestore.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "pubsub.googleapis.com",
    "run.googleapis.com",
    "storage.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}
