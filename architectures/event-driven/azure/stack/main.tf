data "azurerm_client_config" "current" {}

locals {
  name = "${var.project}-${var.environment}"

  # Function apps, the Service Bus namespace, PostgreSQL, Key Vault and storage accounts are global DNS names.
  # A short suffix derived from the subscription and the name keeps them unique and stable across plans
  # (the same idea as ARM's uniqueString()).
  suffix  = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${local.name}"), 0, 6)
  compact = replace(local.name, "-", "")

  # The three consumers. Each one gets its own Service Bus subscription (with its own dead-letter queue),
  # its own Function App, identity and storage account, so a slow or broken consumer never holds the others back.
  #   filter: event type the subscription admits (null = every event on the topic)
  #   short:  three letters for the 24-character storage account name
  consumers = {
    billing       = { filter = "order.created", short = "bil" }
    notifications = { filter = "order.created", short = "ntf" }
    analytics     = { filter = null, short = "ana" }
  }

  servicebus_fqdn = "${azurerm_servicebus_namespace.this.name}.servicebus.windows.net"
}

resource "azurerm_resource_group" "this" {
  name     = "${local.name}-event-driven"
  location = var.location
  tags     = var.tags

  lifecycle {
    precondition {
      condition     = length(local.name) <= 24
      error_message = "project and environment together must stay within 23 characters: container app names (<name>-migrate) are limited to 32."
    }
  }
}

# Prod: a delete lock on the whole resource group (database, bus, lake, key vault).
resource "azurerm_management_lock" "this" {
  count = var.delete_lock ? 1 : 0

  name       = "${local.name}-do-not-delete"
  scope      = azurerm_resource_group.this.id
  lock_level = "CanNotDelete"
  notes      = "Remove this lock deliberately before destroying the environment."
}
