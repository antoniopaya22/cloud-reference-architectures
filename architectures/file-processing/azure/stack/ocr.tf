# Document Intelligence: the processor calls the prebuilt Read model with its managed identity (keys are
# disabled, so the custom subdomain is required for Entra ID tokens).
# No customer-managed key here: CMK on Azure AI services cannot be set at creation, turns on a system
# identity of its own and pins a key version that must be updated by hand after every rotation. The service
# keeps analyze results for 24 hours; the processor deletes each result as soon as it has read it.
resource "azurerm_cognitive_account" "docintel" {
  name                               = "${local.name}-docintel-${local.suffix}"
  location                           = azurerm_resource_group.this.location
  resource_group_name                = azurerm_resource_group.this.name
  kind                               = "FormRecognizer"
  sku_name                           = var.document_intelligence_sku
  custom_subdomain_name              = "${local.name}-docintel-${local.suffix}"
  local_auth_enabled                 = false
  public_network_access_enabled      = true # Flex Consumption without VNet integration; Entra ID only
  outbound_network_access_restricted = true # documents are sent in the request body; it fetches nothing
  tags                               = var.tags

  # checkov:skip=CKV2_AZURE_22:See the comment above: CMK pins a key version and needs manual updates after each rotation; the processor deletes analyze results right after reading them.
  # checkov:skip=CKV_AZURE_238:The account calls nothing and uses no customer-managed key, so an identity would never be used; callers authenticate with their own identities.
  # checkov:skip=CKV_AZURE_134:Flex Consumption without VNet integration has no fixed egress; access is Entra ID only (local auth disabled). Add a private endpoint with VNet integration.
}
