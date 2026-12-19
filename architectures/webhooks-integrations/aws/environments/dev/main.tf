locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  webhook_providers = var.webhook_providers
  target_url        = var.target_url
  alarm_email       = var.alarm_email

  receiver_memory_mb            = 256
  receiver_reserved_concurrency = 5
  throttle_rate_limit           = 10
  throttle_burst_limit          = 20
  processor_max_concurrency     = 2
  max_receive_count             = 3
  inbox_retention_days          = 7

  log_retention_days  = 14
  deletion_protection = false
}
