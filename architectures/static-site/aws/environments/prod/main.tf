locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  aliases                    = var.aliases
  cloudfront_certificate_arn = var.cloudfront_certificate_arn
  assets_path                = var.assets_path

  html_edge_ttl_seconds       = 3600
  waf_rate_limit              = 2000
  form_rate_limit             = 50
  lambda_memory_mb            = 256
  lambda_reserved_concurrency = 20
  submission_retention_days   = 90
  log_retention_days          = 365
  force_destroy               = false
}
