locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  cors_allowed_origins = var.cors_allowed_origins
  jwt_issuer           = var.jwt_issuer
  jwt_audience         = var.jwt_audience
  jwt_tenant_claim     = var.jwt_tenant_claim
  alarm_email          = var.alarm_email

  max_upload_mb             = 50
  upload_url_ttl_seconds    = 300
  original_retention_days   = 90
  quarantine_retention_days = 30
  processor_memory_mb       = 1024
  processor_max_concurrency = 20
  api_reserved_concurrency  = 100
  throttle_rate_limit       = 100
  throttle_burst_limit      = 200
  log_retention_days        = 365
  queue_age_alarm_seconds   = 600
  deletion_protection       = true
}
