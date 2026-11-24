locals {
  environment = "dev"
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
  api_cpu       = 256
  api_memory_mb = 512
  api_min_tasks = 1
  api_max_tasks = 2

  db_min_acu               = 0 # pauses when idle
  db_max_acu               = 2
  db_instances             = 1
  db_backup_retention_days = 1

  cache_max_storage_gb      = 1
  cache_max_ecpu_per_second = 5000

  waf_rate_limit      = 1000
  log_retention_days  = 14
  deletion_protection = false
}
