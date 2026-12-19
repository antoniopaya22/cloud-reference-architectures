locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project            = var.project
  environment        = local.environment
  location           = var.location
  tags               = local.tags
  live_release       = var.live_release
  assets_path        = var.assets_path
  custom_domain      = var.custom_domain
  dns_zone_id        = var.dns_zone_id
  deployer_ip_ranges = var.deployer_ip_ranges

  html_cache_duration        = "00:05:00"
  form_rate_limit_per_minute = 20

  function_instance_memory_mb       = 2048
  function_max_instances            = 40
  function_storage_replication_type = "ZRS"
  site_replication_type             = "ZRS"
  submission_retention_days         = 90

  log_retention_days = 365
  delete_lock        = true
}
