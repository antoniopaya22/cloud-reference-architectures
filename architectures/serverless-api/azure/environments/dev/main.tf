locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project         = var.project
  environment     = local.environment
  location        = var.location
  tags            = local.tags
  publisher_email = var.publisher_email

  function_instance_memory_mb = 512
  function_max_instances      = 10
  function_http_concurrency   = 16
  rate_limit_calls            = 1200
  rate_limit_period_seconds   = 60
  log_retention_days          = 30
  cosmos_backup_tier          = "Continuous7Days"
  storage_replication_type    = "LRS"
  deletion_protection         = false
}
