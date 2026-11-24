# One customer-managed key per stack: encrypts the documents and the ingestion queue, rotates yearly, and
# can be audited or revoked independently of other stacks. Nothing at runtime reads this vault: Storage
# reaches it as a trusted service with the encryption identity.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault" "stack" {
  name                       = local.key_vault_name
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "premium" # HSM-protected keys
  rbac_authorization_enabled = true
  purge_protection_enabled   = true # required by Storage customer-managed keys
  soft_delete_retention_days = 90
  tags                       = var.tags

  public_network_access_enabled = true # data plane still denied by default, see network_acls
  network_acls {
    bypass         = "AzureServices" # Storage reaches the key as a trusted service
    default_action = "Deny"
    ip_rules       = var.deployer_ip_ranges # Terraform creates and reads the key through the data plane
  }

  # checkov:skip=CKV_AZURE_189:Public access stays on only so the firewall can admit deployer_ip_ranges (Terraform manages the key); default action is Deny.
  # checkov:skip=CKV2_AZURE_32:No runtime component reads the vault; Storage reaches it as a trusted service. Add a private endpoint when your runners sit in the VNet.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault_key" "stack" {
  name         = "${local.name}-ai-rag"
  key_vault_id = azurerm_key_vault.stack.id
  key_type     = "RSA-HSM"
  key_size     = 3072
  key_opts     = ["wrapKey", "unwrapKey"]
  tags         = var.tags

  rotation_policy {
    expire_after         = "P730D"
    notify_before_expiry = "P30D"

    automatic {
      time_after_creation = "P365D"
    }
  }

  # checkov:skip=CKV_AZURE_40:rotation_policy creates a new version every year and expires each one after two; a fixed expiration_date in code would replace the key.
}

# Identity that Storage uses to wrap and unwrap its data keys. Nothing else uses it.
resource "azurerm_user_assigned_identity" "encryption" {
  name                = "${local.name}-cmk"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_role_assignment" "encryption_key" {
  scope                = azurerm_key_vault_key.stack.resource_versionless_id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.encryption.principal_id
  principal_type       = "ServicePrincipal"
}
