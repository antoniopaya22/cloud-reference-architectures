locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  lambda_memory_mb            = 512
  lambda_reserved_concurrency = 100
  throttle_rate_limit         = 200
  throttle_burst_limit        = 400
  log_retention_days          = 365
  deletion_protection         = true
}
