locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  api_image                  = var.api_image
  aliases                    = var.aliases
  cloudfront_certificate_arn = var.cloudfront_certificate_arn
  alb_certificate_arn        = var.alb_certificate_arn
  alb_origin_domain_name     = var.alb_origin_domain_name

  nat_gateway   = false
  api_cpu       = 512
  api_memory_mb = 1024
  api_min_tasks = 2 # one per AZ
  api_max_tasks = 6

  db_min_acu               = 0.5
  db_max_acu               = 16
  db_instances             = 2 # writer + reader in another AZ
  db_backup_retention_days = 14

  cache_max_storage_gb      = 5
  cache_max_ecpu_per_second = 20000

  waf_rate_limit      = 2000
  log_retention_days  = 365
  deletion_protection = true
}
