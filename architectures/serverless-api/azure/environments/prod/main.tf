locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project         = var.project
  environment     = local.environment
  location        = var.location
  tags            = local.tags
  publisher_email = var.publisher_email

  function_instance_memory_mb = 2048
  function_max_instances      = 100
  function_http_concurrency   = 16
  rate_limit_calls            = 12000
  rate_limit_period_seconds   = 60
  log_retention_days          = 365
  cosmos_backup_tier          = "Continuous30Days"
  storage_replication_type    = "ZRS"
  deletion_protection         = true
}
