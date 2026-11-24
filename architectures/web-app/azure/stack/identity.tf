# The API's own identity. User-assigned so it exists before the container app and can be granted
# access to Key Vault, PostgreSQL and Redis first; the app never holds a password for any of them.
resource "azurerm_user_assigned_identity" "api" {
  name                = "${local.name}-api"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Read the secrets of this vault only (no list of other vaults, no write).
resource "azurerm_role_assignment" "api_key_vault" {
  scope                = azurerm_key_vault.this.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
  principal_type       = "ServicePrincipal"
}

# Redis data access with an Entra token instead of an access key ("default" access policy).
resource "azurerm_managed_redis_access_policy_assignment" "api" {
  managed_redis_id = azurerm_managed_redis.this.id
  object_id        = azurerm_user_assigned_identity.api.principal_id
}

# Optional convenience for a person applying with their own credentials: data-plane access to the
# two resources Terraform writes into (the vault secret) or CI uploads to (the SPA files).
# In CI, grant these roles from architectures/iam-keyless-ci and set this to false.
resource "azurerm_role_assignment" "deployer" {
  for_each = var.grant_deployer_data_access ? {
    key-vault = { scope = azurerm_key_vault.this.id, role = "Key Vault Secrets Officer" }
    spa       = { scope = azurerm_storage_account.spa.id, role = "Storage Blob Data Contributor" }
  } : {}

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = data.azurerm_client_config.current.object_id
}
