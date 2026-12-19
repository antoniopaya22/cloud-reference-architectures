locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  webhook_providers = var.webhook_providers
  target_url        = var.target_url
  receiver_image    = var.receiver_image
  alert_email       = var.alert_email

  receiver_min_instances  = 0 # scales to zero between bursts
  receiver_max_instances  = 3
  processor_max_instances = 2
  max_delivery_attempts   = 5
  inbox_retention_days    = 7
  topic_retention         = "86400s"
  lag_alert_seconds       = 900
  deletion_protection     = false
}
