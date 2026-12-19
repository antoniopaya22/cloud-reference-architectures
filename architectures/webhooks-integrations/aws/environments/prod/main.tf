locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  webhook_providers = var.webhook_providers
  target_url        = var.target_url
  alarm_email       = var.alarm_email

  # The receiver must never be the bottleneck: providers retry (and some disable the endpoint) on errors.
  receiver_memory_mb            = 512
  receiver_reserved_concurrency = 50
  throttle_rate_limit           = 200
  throttle_burst_limit          = 400
  # The processor is the pace of calls to the third party: raise it only as far as its rate limit allows.
  processor_max_concurrency = 10
  max_receive_count         = 5
  inbox_retention_days      = 30

  log_retention_days  = 365
  deletion_protection = true
}
