# Each runtime component has its own user-assigned identity with only what it uses, scoped to the
# container, queue or table it touches.
#
#   api        incoming: create blobs (and sign user delegation SAS for that)   table files: read/write
#   processor  incoming: read + delete    clean: create + read    quarantine: create only
#              scan-results queue: read + process    table files: read/write    Document Intelligence: use
#   events     scan-results queue: send    deadletter container: write
#
# The processor holds no Storage Blob Delegator role: it cannot mint SAS tokens.

resource "azurerm_user_assigned_identity" "app" {
  for_each = local.apps

  name                = "${local.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Event Grid delivers to the queue and writes dead letters with this identity.
resource "azurerm_user_assigned_identity" "events" {
  name                = "${local.name}-events"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Create-only data role: write a blob, nothing else (no read, list, delete or tags).
# A user delegation SAS grants at most the intersection of its own permissions and the signer's RBAC
# permissions, so the SAS the API hands out can never read or delete, whatever it says.
resource "azurerm_role_definition" "blob_create" {
  name              = "${local.name}-blob-create-${local.suffix}"
  scope             = azurerm_resource_group.this.id
  description       = "Create blobs in one container; no read, list, delete or tag access."
  assignable_scopes = [azurerm_resource_group.this.id]

  permissions {
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
    ]
  }
}

locals {
  data_roles = {
    # API
    api_delegator = { principal = "api", role = "Storage Blob Delegator", scope = azurerm_storage_account.uploads.id }
    api_table     = { principal = "api", role = "Storage Table Data Contributor", scope = local.table_scope }

    # Processor
    processor_incoming     = { principal = "processor", role = "Storage Blob Data Contributor", scope = local.incoming_scope }
    processor_clean_read   = { principal = "processor", role = "Storage Blob Data Reader", scope = local.files_containers["clean"] }
    processor_queue_read   = { principal = "processor", role = "Storage Queue Data Reader", scope = local.queue_scopes["scan-results"] }
    processor_queue_ack    = { principal = "processor", role = "Storage Queue Data Message Processor", scope = local.queue_scopes["scan-results"] }
    processor_poison_queue = { principal = "processor", role = "Storage Queue Data Contributor", scope = local.queue_scopes["scan-results-poison"] }
    processor_table        = { principal = "processor", role = "Storage Table Data Contributor", scope = local.table_scope }
    processor_docintel     = { principal = "processor", role = "Cognitive Services User", scope = azurerm_cognitive_account.docintel.id }
  }

  create_roles = {
    api_incoming         = { principal = "api", scope = local.incoming_scope }
    processor_clean      = { principal = "processor", scope = local.files_containers["clean"] }
    processor_quarantine = { principal = "processor", scope = local.files_containers["quarantine"] }
  }
}

resource "azurerm_role_assignment" "data" {
  for_each = local.data_roles

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.app[each.value.principal].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "blob_create" {
  for_each = local.create_roles

  scope              = each.value.scope
  role_definition_id = azurerm_role_definition.blob_create.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.app[each.value.principal].principal_id
  principal_type     = "ServicePrincipal"
}

# The Functions host keeps leases and its deployment package in blobs of its own account.
resource "azurerm_role_assignment" "host_storage" {
  for_each = local.apps

  scope                = azurerm_storage_account.host[each.key].id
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

resource "azurerm_role_assignment" "events_queue" {
  scope                = local.queue_scopes["scan-results"]
  role_definition_name = "Storage Queue Data Message Sender"
  principal_id         = azurerm_user_assigned_identity.events.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "events_deadletter" {
  scope                = local.files_containers["deadletter"]
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.events.principal_id
  principal_type       = "ServicePrincipal"
}
