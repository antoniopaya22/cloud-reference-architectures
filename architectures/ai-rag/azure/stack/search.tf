# Azure AI Search: vector + keyword (hybrid) retrieval with the permission filter in the query.
# RBAC only (no admin or query keys), no public endpoint. The index itself is created by
# `ingest.py create-index` so its schema lives next to the code that writes it.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # the index is rebuilt from the source documents; prod has the resource group lock
resource "azurerm_search_service" "this" {
  name                = local.search_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = var.search_sku
  replica_count       = var.search_replicas
  partition_count     = 1
  tags                = var.tags

  local_authentication_enabled  = false
  public_network_access_enabled = false

  # Its own identity, for customer-managed keys or indexers later; it is granted nothing here.
  identity {
    type = "SystemAssigned"
  }

  # checkov:skip=CKV_AZURE_208:Indexing SLA needs 3 replicas; set per environment with search_replicas (each replica is a billed search unit).
  # checkov:skip=CKV_AZURE_209:Query SLA needs 2 replicas; set per environment with search_replicas (2 in prod).
}
