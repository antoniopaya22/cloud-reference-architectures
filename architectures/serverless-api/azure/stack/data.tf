# Serverless Cosmos DB for NoSQL: pay per request unit, scales to zero, no keys (Entra ID only).
# tflint-ignore: azurerm_resources_missing_prevent_destroy # deletion_protection puts a CanNotDelete lock per environment; prevent_destroy cannot vary per environment
resource "azurerm_cosmosdb_account" "this" {
  name                = "${local.name}-cosmos-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  offer_type          = "Standard"
  kind                = "GlobalDocumentDB"
  tags                = var.tags

  local_authentication_enabled       = false # data plane only through Entra ID RBAC
  access_key_metadata_writes_enabled = false
  minimal_tls_version                = "Tls12"
  public_network_access_enabled      = true

  capabilities {
    name = "EnableServerless"
  }

  consistency_policy {
    consistency_level = "Session"
  }

  geo_location {
    location          = azurerm_resource_group.this.location
    failover_priority = 0
  }

  backup {
    type = "Continuous"
    tier = var.cosmos_backup_tier
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }
  default_identity_type = "UserAssignedIdentity=${azurerm_user_assigned_identity.encryption.id}"
  key_vault_key_id      = azurerm_key_vault_key.stack.versionless_id

  depends_on = [azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV_AZURE_140:Disabled with local_authentication_enabled = false (azurerm 5 name); the check reads the removed local_authentication_disabled argument.
  # checkov:skip=CKV_AZURE_99:Flex Consumption without VNet integration has no fixed egress IPs; access is Entra ID RBAC only (local auth disabled).
  # checkov:skip=CKV_AZURE_101:Same as above: public endpoint, key-less; add a private endpoint together with VNet integration.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_cosmosdb_sql_database" "items" {
  name                = "items"
  resource_group_name = azurerm_resource_group.this.name
  account_name        = azurerm_cosmosdb_account.this.name
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_cosmosdb_sql_container" "items" {
  name                  = "items"
  resource_group_name   = azurerm_resource_group.this.name
  account_name          = azurerm_cosmosdb_account.this.name
  database_name         = azurerm_cosmosdb_sql_database.items.name
  partition_key_paths   = ["/id"]
  partition_key_version = 2
}

resource "azurerm_management_lock" "cosmos" {
  count = var.deletion_protection ? 1 : 0

  name       = "${local.name}-cosmos-no-delete"
  scope      = azurerm_cosmosdb_account.this.id
  lock_level = "CanNotDelete"
  notes      = "Holds the items data; remove the lock deliberately before deleting."
}
