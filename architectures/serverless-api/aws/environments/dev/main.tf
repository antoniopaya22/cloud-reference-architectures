locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  lambda_memory_mb            = 256
  lambda_reserved_concurrency = 10
  throttle_rate_limit         = 20
  throttle_burst_limit        = 40
  log_retention_days          = 14
  deletion_protection         = false
}
