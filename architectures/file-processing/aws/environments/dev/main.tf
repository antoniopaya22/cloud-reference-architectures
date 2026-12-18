locals {
  environment = "dev"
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

  max_upload_mb             = 20
  upload_url_ttl_seconds    = 300
  original_retention_days   = 7
  quarantine_retention_days = 3
  processor_memory_mb       = 512
  processor_max_concurrency = 3
  api_reserved_concurrency  = 10
  throttle_rate_limit       = 20
  throttle_burst_limit      = 40
  log_retention_days        = 14
  queue_age_alarm_seconds   = 900
  deletion_protection       = false
}
