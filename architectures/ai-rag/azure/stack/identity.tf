# Each runtime component has its own user-assigned identity with only what it uses. No component holds
# a key: every call carries an Entra ID token for its identity.

locals {
  search_index_scope = "${azurerm_search_service.this.id}/indexes/${local.search_index}"
}

# Orchestrator: query the index and call the two model deployments. It cannot read the documents.
resource "azurerm_user_assigned_identity" "orchestrator" {
  name                = "${local.name}-rag-api"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Ingestion job: read the documents and the queue, compute embeddings, write chunks to the index.
resource "azurerm_user_assigned_identity" "ingest" {
  name                = "${local.name}-rag-ingest"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Index setup job: creates or updates the index definition, which needs a management role on the service.
# Kept apart so neither runtime identity can change or delete the index.
resource "azurerm_user_assigned_identity" "index_admin" {
  name                = "${local.name}-rag-index-admin"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

locals {
  # Azure RBAC cannot scope a role to one model deployment, only to the account: both identities can call
  # any deployment in it. Keep this account for this application only.
  role_assignments = {
    orchestrator-models = { principal = "orchestrator", scope = azurerm_cognitive_account.this.id, role = "Cognitive Services OpenAI User" }
    orchestrator-index  = { principal = "orchestrator", scope = local.search_index_scope, role = "Search Index Data Reader" }
    orchestrator-traces = { principal = "orchestrator", scope = azurerm_application_insights.this.id, role = "Monitoring Metrics Publisher" }

    ingest-documents = { principal = "ingest", scope = azurerm_storage_container.docs.id, role = "Storage Blob Data Reader" }
    ingest-queue     = { principal = "ingest", scope = azurerm_storage_queue.ingest.id, role = "Storage Queue Data Message Processor" }
    ingest-queue-len = { principal = "ingest", scope = azurerm_storage_queue.ingest.id, role = "Storage Queue Data Reader" } # queue length for the scale rule
    ingest-models    = { principal = "ingest", scope = azurerm_cognitive_account.this.id, role = "Cognitive Services OpenAI User" }
    ingest-index     = { principal = "ingest", scope = local.search_index_scope, role = "Search Index Data Contributor" }
    ingest-traces    = { principal = "ingest", scope = azurerm_application_insights.this.id, role = "Monitoring Metrics Publisher" }

    index-admin-search = { principal = "index_admin", scope = azurerm_search_service.this.id, role = "Search Service Contributor" }
  }

  principals = {
    orchestrator = azurerm_user_assigned_identity.orchestrator.principal_id
    ingest       = azurerm_user_assigned_identity.ingest.principal_id
    index_admin  = azurerm_user_assigned_identity.index_admin.principal_id
  }
}

resource "azurerm_role_assignment" "runtime" {
  for_each = local.role_assignments

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = local.principals[each.value.principal]
  principal_type       = "ServicePrincipal"
}

# Event Grid delivers blob events to the queue with the system topic's identity.
resource "azurerm_role_assignment" "events_to_queue" {
  scope                = azurerm_storage_queue.ingest.id
  role_definition_name = "Storage Queue Data Message Sender"
  principal_id         = azurerm_eventgrid_system_topic.docs.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}

# Pull images from your registry with the apps' identities (no admin user, no password).
resource "azurerm_role_assignment" "acr_pull" {
  for_each = var.container_registry_id == null ? {} : local.principals

  scope                = var.container_registry_id
  role_definition_name = "AcrPull"
  principal_id         = each.value
  principal_type       = "ServicePrincipal"
}

# Optional convenience for a person applying with their own credentials: upload documents by hand.
# In CI, grant this from architectures/iam-keyless-ci and set grant_deployer_data_access = false.
resource "azurerm_role_assignment" "deployer_documents" {
  count = var.grant_deployer_data_access ? 1 : 0

  scope                = azurerm_storage_container.docs.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
}
