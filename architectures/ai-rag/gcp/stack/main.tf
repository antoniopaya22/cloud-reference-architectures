locals {
  name = "${var.project}-${var.environment}"

  # Project and region come from the provider configured in the environment root.
  project_id = data.google_client_config.current.project
  region     = data.google_client_config.current.region

  # Vertex AI and Model Armor can live in another location than the data (model and filter availability differ per region).
  vertex_location      = coalesce(var.vertex_location, local.region)
  model_armor_location = coalesce(var.model_armor_location, local.region)

  # Bucket names are global: a short suffix derived from the GCP project keeps them unique and stable.
  suffix = substr(sha256("${local.project_id}/${local.name}"), 0, 6)

  # Service account ids are limited to 30 characters.
  sa_prefix = trimsuffix(substr(local.name, 0, 20), "-")
}

data "google_client_config" "current" {}

data "google_project" "this" {}
