locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  domain      = var.domain

  api_image          = var.api_image
  db_admin_iam_users = var.db_admin_iam_users

  api_min_instances     = 0
  api_max_instances     = 3
  db_tier               = "db-custom-1-3840"
  db_high_availability  = false
  db_backup_retention   = 7
  cache_node_type       = "SHARED_CORE_NANO"
  cache_replica_count   = 0
  rate_limit_per_minute = 300
  deletion_protection   = false
}
