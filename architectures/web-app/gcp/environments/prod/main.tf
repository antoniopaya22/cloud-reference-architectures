locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  domain      = var.domain

  api_image          = var.api_image
  db_admin_iam_users = var.db_admin_iam_users

  api_min_instances     = 1
  api_max_instances     = 20
  db_tier               = "db-custom-2-7680"
  db_high_availability  = true
  db_backup_retention   = 30
  cache_node_type       = "HIGHMEM_MEDIUM"
  cache_replica_count   = 1
  rate_limit_per_minute = 600
  deletion_protection   = true
}
