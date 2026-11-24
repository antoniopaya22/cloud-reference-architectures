locals {
  name = "${var.project}-${var.environment}"

  # Service Bus, Key Vault and storage names are global DNS names. A short suffix derived from the
  # subscription and the name keeps them unique and stable across plans (like ARM's uniqueString()).
  suffix  = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact = replace(local.name, "-", "")

  # Container app and job names: 2-32 lowercase letters, digits and hyphens; the longest suffix is "-cron".
  app_prefix = trimsuffix(substr(local.name, 0, 27), "-")

  queue_name   = "jobs"
  table_name   = "jobs"
  results_name = "results"
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-background-jobs"
  location = var.location
  tags     = var.tags
}

# Prod: delete locks on the two resources that hold state (pending work, job status and results).
resource "azurerm_management_lock" "data" {
  for_each = var.deletion_protection ? {
    servicebus = azurerm_servicebus_namespace.this.id
    storage    = azurerm_storage_account.this.id
  } : {}

  name       = "${local.name}-${each.key}-no-delete"
  scope      = each.value
  lock_level = "CanNotDelete"
  notes      = "Holds pending jobs, job status or results; remove the lock deliberately before deleting."
}
