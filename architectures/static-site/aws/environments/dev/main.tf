locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  aliases                    = var.aliases
  cloudfront_certificate_arn = var.cloudfront_certificate_arn
  assets_path                = var.assets_path

  html_edge_ttl_seconds       = 60
  waf_rate_limit              = 1000
  form_rate_limit             = 20
  lambda_memory_mb            = 256
  lambda_reserved_concurrency = 2
  submission_retention_days   = 7
  log_retention_days          = 14
  force_destroy               = true
}
