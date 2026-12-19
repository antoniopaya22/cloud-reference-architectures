# Who can do what, in one file. Each app has its own user-assigned identity and only the roles it uses, each
# scoped to the single resource it touches. No keys, passwords or connection strings anywhere.
#
#   receiver:  reads the signing secrets (each secret, nothing else in the vault), creates inbox items and
#              updates their status, sends to the queue.
#   processor: reads inbox items and updates their status, receives from the queue. No secret at all.

resource "azurerm_user_assigned_identity" "app" {
  for_each = local.apps

  name                = "${local.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# One assignment per signing secret, scoped to that secret: the receiver cannot list the vault, read the
# stack key or any secret added to the vault later.
resource "azurerm_role_assignment" "signing_secret" {
  for_each = azurerm_key_vault_secret.signing

  scope                = each.value.resource_versionless_id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.app["receiver"].principal_id
  principal_type       = "ServicePrincipal"
}

# The receiver may only send to the queue and the processor only receive from it; neither can manage it.
resource "azurerm_role_assignment" "queue" {
  for_each = {
    receiver  = "Azure Service Bus Data Sender"
    processor = "Azure Service Bus Data Receiver"
  }

  scope                = azurerm_servicebus_queue.webhooks.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.app[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# Cosmos DB data-plane roles limited to what each app does, on the inbox container only. Neither can delete
# (the TTL does) or query across partitions.
locals {
  inbox_actions = {
    receiver = [
      "Microsoft.DocumentDB/databaseAccounts/readMetadata",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/create",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/read",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/replace",
    ]
    processor = [
      "Microsoft.DocumentDB/databaseAccounts/readMetadata",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/read",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/replace",
    ]
  }
}

resource "azurerm_cosmosdb_sql_role_definition" "inbox" {
  for_each = local.inbox_actions

  name                = "${local.name}-${each.key}-inbox"
  resource_group_name = azurerm_resource_group.this.name
  account_name        = azurerm_cosmosdb_account.this.name
  type                = "CustomRole"
  assignable_scopes   = [local.inbox_scope]

  permissions {
    data_actions = each.value
  }
}

resource "azurerm_cosmosdb_sql_role_assignment" "inbox" {
  for_each = local.inbox_actions

  resource_group_name = azurerm_resource_group.this.name
  account_name        = azurerm_cosmosdb_account.this.name
  role_definition_id  = azurerm_cosmosdb_sql_role_definition.inbox[each.key].id
  principal_id        = azurerm_user_assigned_identity.app[each.key].principal_id
  scope               = local.inbox_scope
}

# The Functions host keeps leases and its deployment package in blobs of the app's own account.
resource "azurerm_role_assignment" "host_storage" {
  for_each = local.apps

  scope                = azurerm_storage_account.app[each.key].id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.app[each.key].principal_id
  principal_type       = "ServicePrincipal"
}

# Application Insights has local (key) auth disabled: senders need this role.
resource "azurerm_role_assignment" "telemetry" {
  for_each = local.apps

  scope                = azurerm_application_insights.this.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.app[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
