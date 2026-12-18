locals {
  name = "${var.project}-${var.environment}"

  # Bucket names are global: a short suffix derived from the GCP project keeps them unique and stable.
  suffix = substr(sha256("${data.google_client_config.this.project}/${local.name}"), 0, 6)

  # Service account ids are limited to 30 characters.
  sa_prefix = trimsuffix(substr(local.name, 0, 20), "-")

  # Google-managed service agents that act on the stack's resources.
  pubsub_agent = "serviceAccount:service-${data.google_project.this.number}@gcp-sa-pubsub.iam.gserviceaccount.com"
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
    "firestore.googleapis.com",
    "monitoring.googleapis.com",
    "pubsub.googleapis.com",
    "run.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}
