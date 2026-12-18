locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  location    = var.location
  tags        = local.tags

  app_image                   = var.app_image
  container_registry_id       = var.container_registry_id
  orders_allowed_ip_ranges    = var.orders_allowed_ip_ranges
  postgres_admin_group        = var.postgres_admin_group
  communication_service       = var.communication_service
  alert_email                 = var.alert_email
  key_vault_allowed_ip_ranges = var.key_vault_allowed_ip_ranges

  orders_min_replicas = 2
  zone_redundant      = true
  orders_max_replicas = 10
  relay_cron          = "*/1 * * * *"
  relay_poll_seconds  = 50 # keeps polling every second: about one second from commit to topic

  postgres_sku                   = "GP_Standard_D2ds_v5"
  postgres_storage_mb            = 131072
  postgres_backup_retention_days = 35
  postgres_high_availability     = true

  max_delivery_count          = 10
  function_instance_memory_mb = 2048
  consumer_max_instances      = 40
  storage_replication_type    = "ZRS"
  log_retention_days          = 365
  delete_lock                 = true
}
