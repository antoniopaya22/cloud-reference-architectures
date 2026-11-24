locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project            = var.project
  environment        = local.environment
  location           = var.location
  tags               = local.tags
  api_image          = var.api_image
  deployer_ip_ranges = var.deployer_ip_ranges

  api_cpu          = 1
  api_memory       = "2Gi"
  api_min_replicas = 2
  api_max_replicas = 10
  zone_redundant   = true

  postgres_sku                   = "GP_Standard_D2ds_v5"
  postgres_backup_retention_days = 35
  postgres_geo_redundant_backup  = true
  postgres_high_availability     = true

  redis_sku               = "Balanced_B1"
  redis_high_availability = true

  spa_replication_type      = "ZRS"
  waf_rate_limit_per_minute = 1000
  log_retention_days        = 365
  delete_lock               = true
}
