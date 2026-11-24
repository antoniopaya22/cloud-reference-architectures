locals {
  environment = "dev"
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

  orders_min_replicas = 0 # scale to zero
  zone_redundant      = false
  orders_max_replicas = 2
  relay_cron          = "*/1 * * * *"
  relay_poll_seconds  = 0 # drain once a minute: up to a minute of latency, a few seconds of compute per run

  postgres_sku                   = "B_Standard_B1ms"
  postgres_storage_mb            = 32768
  postgres_backup_retention_days = 7
  postgres_high_availability     = false

  max_delivery_count          = 5
  function_instance_memory_mb = 512
  consumer_max_instances      = 5
  storage_replication_type    = "LRS"
  log_retention_days          = 30
  delete_lock                 = false
}
