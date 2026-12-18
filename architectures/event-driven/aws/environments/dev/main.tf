locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  permissions_boundary_arn = var.permissions_boundary_arn

  project     = var.project
  environment = local.environment

  # The database pauses at 0 ACU after 5 idle minutes. The relay runs every 10 minutes and drains once,
  # so an idle dev environment costs storage only; invoke the relay by hand to publish right away.
  db_min_acu               = 0
  db_max_acu               = 2
  db_instances             = 1
  db_backup_retention_days = 1
  relay_schedule           = "rate(10 minutes)"
  relay_poll_seconds       = 0

  orders_reserved_concurrency = 5
  consumer_max_concurrency    = 2
  consumer_max_receive_count  = 3
  archive_retention_days      = 7
  analytics_buffer_seconds    = 60

  notification_email = var.notification_email
  alarm_email        = var.alarm_email

  log_retention_days  = 14
  deletion_protection = false
}
