data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Function apps, Cosmos DB, Service Bus, Key Vault and storage names are global DNS names. A short suffix
  # derived from the subscription and the name keeps them unique and stable across plans (like ARM's
  # uniqueString()). Cosmos DB account names are limited to 44 characters, hence the shortened prefix.
  suffix       = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact      = replace(local.name, "-", "")
  cosmos_name  = "${trimsuffix(substr(local.name, 0, 30), "-")}-inbox-${local.suffix}"
  queue_name   = "webhooks"
  inbox_ttl    = var.inbox_retention_days * 86400
  servicebus   = "${azurerm_servicebus_namespace.this.name}.servicebus.windows.net"
  inbox_scope  = "${azurerm_cosmosdb_account.this.id}/dbs/${azurerm_cosmosdb_sql_database.webhooks.name}/colls/${azurerm_cosmosdb_sql_container.inbox.name}"
  secret_names = { for p in var.webhook_providers : p => "webhook-${p}" }

  # The two Function Apps. Flex Consumption hosts one app per plan, so each has its own plan, storage
  # account, identity and instance cap.
  #   short: three letters for the 24-character storage account name
  apps = {
    receiver  = { short = "rcv" }
    processor = { short = "prc" }
  }
}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-webhooks"
  location = var.location
  tags     = var.tags
}

# Prod: delete locks on the resources that hold events (the inbox and the queue with its dead letters).
resource "azurerm_management_lock" "data" {
  for_each = var.deletion_protection ? {
    cosmos     = azurerm_cosmosdb_account.this.id
    servicebus = azurerm_servicebus_namespace.this.id
  } : {}

  name       = "${local.name}-${each.key}-no-delete"
  scope      = each.value
  lock_level = "CanNotDelete"
  notes      = "Holds received webhooks, pending messages or dead letters; remove the lock deliberately before deleting."
}
