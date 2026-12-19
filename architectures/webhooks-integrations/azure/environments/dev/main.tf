locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  location    = var.location
  tags        = local.tags

  webhook_providers              = var.webhook_providers
  target_url                     = var.target_url
  alert_email                    = var.alert_email
  grant_deployer_secrets_officer = var.grant_deployer_secrets_officer

  receiver_instance_memory_mb  = 512
  receiver_max_instances       = 5
  receiver_http_concurrency    = 16
  processor_instance_memory_mb = 512
  processor_max_instances      = 1
  inbox_retention_days         = 7
  max_delivery_count           = 5
  backlog_alert_threshold      = 100
  log_retention_days           = 30
  cosmos_backup_tier           = "Continuous7Days"
  storage_replication_type     = "LRS"
  deletion_protection          = false
}
