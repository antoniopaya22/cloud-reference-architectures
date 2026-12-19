locals {
  name = "${var.project}-${var.environment}"

  # Project and region come from the provider configured in the environment root.
  project_id = data.google_client_config.current.project
  region     = data.google_client_config.current.region

  # Bucket names are global: a short suffix derived from the project keeps them unique and stable.
  suffix = substr(sha256("${local.project_id}/${local.name}"), 0, 6)

  # Service account ids are limited to 30 characters.
  sa_prefix = trimsuffix(substr(local.name, 0, 20), "-")

  # Without a domain there is no certificate: the load balancer answers plain HTTP on its IP (trials only).
  https = var.domain != ""

  # The form accepts posts only from the site's own domain when there is one.
  allowed_origins = local.https ? ["https://${var.domain}"] : []

  security_headers = [
    "Strict-Transport-Security: max-age=63072000; includeSubDomains; preload",
    "Content-Security-Policy: ${var.content_security_policy}",
    "X-Content-Type-Options: nosniff",
    "X-Frame-Options: DENY",
    "Referrer-Policy: strict-origin-when-cross-origin",
  ]
}

data "google_client_config" "current" {}

data "google_project" "current" {}
