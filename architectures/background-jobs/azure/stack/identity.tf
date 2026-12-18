# One user-assigned identity per component, each with roles on one queue, table or container only.
# User-assigned so they exist (with their roles) before the apps and jobs that use them start.
locals {
  identities = {
    api       = "API: records a job and sends it to the queue"
    worker    = "Worker: receives jobs, writes results and status"
    scheduler = "Scheduler: sends the periodic job to the queue"
    scaler    = "KEDA scaler: reads the queue length for the worker job"
  }

  queue_scope   = azurerm_servicebus_queue.jobs.id
  table_scope   = "${azurerm_storage_account.this.id}/tableServices/default/tables/${azurerm_storage_table.jobs.name}"
  results_scope = "${azurerm_storage_account.this.id}/blobServices/default/containers/${azurerm_storage_container.results.name}"

  # Data-plane grants, keyed "<identity>-<what>". Nothing is granted at account or namespace level.
  grants = {
    api-queue-send = { identity = "api", scope = local.queue_scope, role = "Azure Service Bus Data Sender" }
    api-status     = { identity = "api", scope = local.table_scope, role = "Storage Table Data Contributor" }

    worker-queue-receive = { identity = "worker", scope = local.queue_scope, role = "Azure Service Bus Data Receiver" }
    worker-status        = { identity = "worker", scope = local.table_scope, role = "Storage Table Data Contributor" }
    worker-results       = { identity = "worker", scope = local.results_scope, role = "Storage Blob Data Contributor" }

    scheduler-queue-send = { identity = "scheduler", scope = local.queue_scope, role = "Azure Service Bus Data Sender" }

    # KEDA reads the queue's runtime properties (active message count) through the Service Bus management
    # API, which needs the Manage right: with Entra ID that is Data Owner. It is scoped to this queue and
    # kept on an identity of its own that the worker code does not use (see README).
    scaler-queue-length = { identity = "scaler", scope = local.queue_scope, role = "Azure Service Bus Data Owner" }
  }

  # Components that run the application image pull it from the registry with their own identity.
  pullers = var.acr_id == null ? [] : ["api", "worker", "scheduler"]

  # <name>.azurecr.io, from the registry's resource ID.
  registry_server = var.acr_id == null ? null : "${lower(element(split("/", var.acr_id), length(split("/", var.acr_id)) - 1))}.azurecr.io"
}

resource "azurerm_user_assigned_identity" "this" {
  for_each = local.identities

  name                = "${local.name}-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = merge(var.tags, { purpose = each.value })
}

resource "azurerm_role_assignment" "runtime" {
  for_each = local.grants

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.this[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "acr_pull" {
  for_each = toset(local.pullers)

  scope                = var.acr_id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.this[each.key].principal_id
  principal_type       = "ServicePrincipal"
}
