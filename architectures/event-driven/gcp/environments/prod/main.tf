locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  db_admin_iam_users = var.db_admin_iam_users
  orders_invokers    = var.orders_invokers
  relay_image        = var.relay_image
  email_sender       = var.email_sender
  alert_email        = var.alert_email

  db_tier              = "db-custom-2-7680"
  db_high_availability = true # standby in a second zone
  db_backup_retention  = 30

  orders_max_instances   = 20
  relay_poll_seconds     = 50 # each execution polls every second for most of the minute
  consumer_max_instances = 20
  max_delivery_attempts  = 10
  topic_retention        = "604800s" # 7 days of replay

  analytics_partition_expiration_days = null # keep history
  lag_alert_seconds                   = 600
  deletion_protection                 = true
}
