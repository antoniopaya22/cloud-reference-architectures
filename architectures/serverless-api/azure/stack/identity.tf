# Each runtime component has its own user-assigned identity with only what it uses.

# Function: reads and writes items, runs its host on its own storage account, sends telemetry.
resource "azurerm_user_assigned_identity" "function" {
  name                = "${local.name}-api-fn"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Gateway: gets Entra ID tokens for the function app and sends telemetry.
resource "azurerm_user_assigned_identity" "gateway" {
  name                = "${local.name}-api-gw"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Cosmos DB data-plane role limited to what the API does (read, create, query), on this container only.
resource "azurerm_cosmosdb_sql_role_definition" "items_rw" {
  name                = "${local.name}-api-items"
  resource_group_name = azurerm_resource_group.this.name
  account_name        = azurerm_cosmosdb_account.this.name
  type                = "CustomRole"
  assignable_scopes   = [azurerm_cosmosdb_account.this.id]

  permissions {
    data_actions = [
      "Microsoft.DocumentDB/databaseAccounts/readMetadata",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/executeQuery",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/read",
      "Microsoft.DocumentDB/databaseAccounts/sqlDatabases/containers/items/create",
    ]
  }
}

resource "azurerm_cosmosdb_sql_role_assignment" "function_items" {
  resource_group_name = azurerm_resource_group.this.name
  account_name        = azurerm_cosmosdb_account.this.name
  role_definition_id  = azurerm_cosmosdb_sql_role_definition.items_rw.id
  principal_id        = azurerm_user_assigned_identity.function.principal_id
  scope               = "${azurerm_cosmosdb_account.this.id}/dbs/${azurerm_cosmosdb_sql_database.items.name}/colls/${azurerm_cosmosdb_sql_container.items.name}"
}

# The Functions host keeps leases and its deployment package in blobs of its own account.
resource "azurerm_role_assignment" "function_storage" {
  scope                = azurerm_storage_account.function.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.function.principal_id
  principal_type       = "ServicePrincipal"
}

# Application Insights has local (key) auth disabled: senders need this role.
resource "azurerm_role_assignment" "telemetry" {
  for_each = {
    function = azurerm_user_assigned_identity.function.principal_id
    gateway  = azurerm_user_assigned_identity.gateway.principal_id
  }

  scope                = azurerm_application_insights.this.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = each.value
  principal_type       = "ServicePrincipal"
}
