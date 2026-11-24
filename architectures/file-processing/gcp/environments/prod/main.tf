locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project             = var.project
  environment         = local.environment
  region              = var.region
  documentai_location = var.documentai_location
  scanner_image       = var.scanner_image

  api_invokers          = var.api_invokers
  allow_unauthenticated = false
  cors_allowed_origins  = var.cors_allowed_origins
  alert_email           = var.alert_email

  scanner_min_instances     = 1
  scanner_max_instances     = 5
  scanner_memory            = "4Gi"
  api_max_instances         = 20
  processor_max_instances   = 10
  processor_memory          = "1Gi"
  max_upload_mb             = 20
  upload_url_ttl_seconds    = 300
  incoming_retention_days   = 2
  clean_retention_days      = 90
  quarantine_retention_days = 30
  event_age_alert_seconds   = 600
  deletion_protection       = true
}
