# One customer-managed key per stack: encrypts the four storage accounts (uploads, files and the two
# function hosts), rotates yearly, and can be audited or revoked independently of other stacks.
# Log Analytics is not on it: workspace CMK needs a dedicated cluster (100 GB/day commitment).
# Document Intelligence is not on it either: see ocr.tf.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault" "stack" {
  name                       = "${substr(local.compact, 0, 14)}kv${local.suffix}"
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "premium" # HSM-protected keys
  rbac_authorization_enabled = true
  purge_protection_enabled   = true # required by Storage customer-managed keys
  soft_delete_retention_days = 90
  tags                       = var.tags

  network_acls {
    bypass         = "AzureServices" # Storage reaches the key as a trusted service
    default_action = length(var.key_vault_allowed_ip_ranges) > 0 ? "Deny" : "Allow"
    ip_rules       = var.key_vault_allowed_ip_ranges
  }

  # checkov:skip=CKV_AZURE_109:Firewall closes when key_vault_allowed_ip_ranges is set; Terraform must reach the data plane to manage the key, and access is Entra ID RBAC only.
  # checkov:skip=CKV_AZURE_189:Same as above: a private endpoint needs a VNet and runners inside it, which this serverless stack does not have.
  # checkov:skip=CKV2_AZURE_32:Same as above: no VNet in this stack; add a private endpoint when your CI runs in your network.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault_key" "stack" {
  name         = "${local.name}-file-processing"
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

# Identity the storage accounts use to wrap and unwrap their data keys. Nothing else uses it.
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
