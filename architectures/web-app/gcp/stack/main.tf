locals {
  name = "${var.project}-${var.environment}"

  # Project and region come from the provider configured in the environment root.
  project_id = data.google_client_config.current.project
  region     = data.google_client_config.current.region

  # Without a domain there is no certificate: the load balancer answers plain HTTP on its IP (trials only).
  https = var.domain != ""
}

data "google_client_config" "current" {}
