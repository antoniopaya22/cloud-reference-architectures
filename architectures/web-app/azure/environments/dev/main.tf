locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project            = var.project
  environment        = local.environment
  location           = var.location
  tags               = local.tags
  api_image          = var.api_image
  deployer_ip_ranges = var.deployer_ip_ranges

  api_cpu          = 0.25
  api_memory       = "0.5Gi"
  api_min_replicas = 0
  api_max_replicas = 3
  zone_redundant   = false

  postgres_sku                   = "B_Standard_B1ms"
  postgres_backup_retention_days = 7
  postgres_geo_redundant_backup  = false
  postgres_high_availability     = false

  redis_sku               = "Balanced_B0"
  redis_high_availability = false

  spa_replication_type      = "LRS"
  waf_rate_limit_per_minute = 300
  log_retention_days        = 30
  delete_lock               = false
}
