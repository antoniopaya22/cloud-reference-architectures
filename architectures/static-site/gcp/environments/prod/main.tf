locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project      = var.project
  environment  = local.environment
  domain       = var.domain
  live_release = var.live_release
  assets_path  = var.assets_path

  html_cache_seconds        = 300
  rate_limit_per_minute     = 20
  function_memory           = "256Mi"
  function_max_instances    = 20
  submission_retention_days = 90
  deletion_protection       = true
}
