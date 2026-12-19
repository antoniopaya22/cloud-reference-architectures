locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project      = var.project
  environment  = local.environment
  domain       = var.domain
  live_release = var.live_release
  assets_path  = var.assets_path

  html_cache_seconds        = 60
  rate_limit_per_minute     = 10
  function_memory           = "256Mi"
  function_max_instances    = 2
  submission_retention_days = 7
  deletion_protection       = false
}
