locals {
  name = "${var.project}-${var.environment}"

  # Service account ids are limited to 30 characters: 17 for the prefix leaves room for "-billing-push".
  sa_prefix = trimsuffix(substr(local.name, 0, 17), "-")

  # Bucket names are global: a short suffix derived from the GCP project keeps them unique and stable.
  suffix = substr(sha256("${local.project_id}/${local.name}"), 0, 6)

  project_id     = data.google_client_config.this.project
  project_number = data.google_project.this.number

  # The consumers. Each one gets its own subscription, dead-letter topic, identity and alerts.
  function_consumers = toset(["billing", "notifications"])
  consumers          = setunion(local.function_consumers, ["analytics"])

  # Google-managed service agents this stack grants narrow permissions to.
  pubsub_agent = "serviceAccount:service-${local.project_number}@gcp-sa-pubsub.iam.gserviceaccount.com"
}

data "google_client_config" "this" {}

data "google_project" "this" {}

# APIs the stack uses. They stay enabled on destroy: other stacks in the project may rely on them.
resource "google_project_service" "apis" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "bigquery.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudfunctions.googleapis.com",
    "cloudkms.googleapis.com",
    "cloudscheduler.googleapis.com",
    "firestore.googleapis.com",
    "monitoring.googleapis.com",
    "pubsub.googleapis.com",
    "run.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "sqladmin.googleapis.com",
  ])

  service            = each.value
  disable_on_destroy = false
}
