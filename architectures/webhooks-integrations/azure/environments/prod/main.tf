locals {
  environment = "prod"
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

  receiver_instance_memory_mb  = 2048
  receiver_max_instances       = 40
  receiver_http_concurrency    = 16
  processor_instance_memory_mb = 2048
  processor_max_instances      = 5
  inbox_retention_days         = 30
  max_delivery_count           = 10
  backlog_alert_threshold      = 500
  log_retention_days           = 365
  cosmos_backup_tier           = "Continuous30Days"
  storage_replication_type     = "ZRS"
  deletion_protection          = true
}
