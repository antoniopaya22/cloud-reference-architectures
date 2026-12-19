# One Key Vault per stack. It holds the customer-managed key that encrypts the inbox and the function storage
# accounts, and one signing secret per webhook provider. RBAC only: every grant is a role assignment, the
# receiver's scoped to each signing secret (identity.tf).
# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault" "stack" {
  name                       = "${substr(local.compact, 0, 14)}kv${local.suffix}"
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "premium" # HSM-protected keys
  rbac_authorization_enabled = true
  purge_protection_enabled   = true # required by Cosmos DB and Storage customer-managed keys
  soft_delete_retention_days = 90
  tags                       = var.tags

  # The receiver (Flex Consumption without VNet integration) has no fixed egress addresses, so the firewall
  # cannot list it: the data plane stays reachable and admits only Entra ID principals with a role.
  network_acls {
    bypass         = "AzureServices" # Cosmos DB and Storage reach the key as trusted services
    default_action = "Allow"
  }

  # checkov:skip=CKV_AZURE_109:The receiver reads its signing secrets at runtime without VNet integration (no fixed egress IPs); access is Entra ID RBAC scoped to each secret.
  # checkov:skip=CKV_AZURE_189:Same as above: a private endpoint needs the receiver VNet-integrated (see README).
  # checkov:skip=CKV2_AZURE_32:Same as above.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # soft delete with purge protection keeps it recoverable for 90 days
resource "azurerm_key_vault_key" "stack" {
  name         = "${local.name}-webhooks"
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

# Identity Cosmos DB and Storage use to wrap and unwrap their data keys. Nothing else uses it.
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

# --- signing secrets ------------------------------------------------------------------
# One per provider. Terraform writes a random initial value with a write-only argument, so it never reaches the
# plan or the state; normally you then overwrite it with the secret the provider issues (README: Deploy).
# The value may hold several secrets separated by spaces: the receiver accepts a signature made with any of
# them, which is how a rotation avoids rejecting events signed with the previous one.

ephemeral "random_password" "signing" {
  for_each = var.webhook_providers

  length  = 48
  special = false
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # recoverable through the vault soft delete; the provider holds the authoritative copy
resource "azurerm_key_vault_secret" "signing" {
  for_each = var.webhook_providers

  name             = local.secret_names[each.key]
  key_vault_id     = azurerm_key_vault.stack.id
  value_wo         = ephemeral.random_password.signing[each.key].result
  value_wo_version = var.signing_secret_version
  content_type     = "text/plain; space-separated HMAC secrets, current first"
  tags             = var.tags

  depends_on = [azurerm_role_assignment.deployer_secrets]

  # checkov:skip=CKV_AZURE_41:The provider decides when its signing secret rotates; an expiry date here would make the receiver reject every event when it passes. Rotation keeps the old value accepted (README).
}

# Terraform writes the initial secrets through the data plane, which needs a data role. For a person applying
# with their own credentials; in CI grant it from architectures/iam-keyless-ci and set this to false.
resource "azurerm_role_assignment" "deployer_secrets" {
  count = var.grant_deployer_secrets_officer ? 1 : 0

  scope                = azurerm_key_vault.stack.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}
