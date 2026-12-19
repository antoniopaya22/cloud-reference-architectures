locals {
  environment = "dev"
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

  html_cache_duration        = "00:01:00"
  form_rate_limit_per_minute = 10

  function_instance_memory_mb       = 512
  function_max_instances            = 5
  function_storage_replication_type = "LRS"
  site_replication_type             = "LRS"
  submission_retention_days         = 7

  log_retention_days = 30
  delete_lock        = false
}
