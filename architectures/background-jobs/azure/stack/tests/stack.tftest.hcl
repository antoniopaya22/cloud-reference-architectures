# Runs offline: `terraform test` in stack/ needs no Azure subscription.
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000000"
      client_id       = "00000000-0000-0000-0000-000000000000"
    }
  }

  # The provider validates the format of resource IDs it receives, so the run that applies gets real-looking ones.
  mock_resource "azurerm_resource_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs" }
  }
  mock_resource "azurerm_key_vault" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.KeyVault/vaults/acmedevkv000000" }
  }
  mock_resource "azurerm_key_vault_key" {
    defaults = {
      id                      = "https://acmedevkv000000.vault.azure.net/keys/acme-dev-background-jobs/00000000000000000000000000000000"
      versionless_id          = "https://acmedevkv000000.vault.azure.net/keys/acme-dev-background-jobs"
      resource_versionless_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.KeyVault/vaults/acmedevkv000000/keys/acme-dev-background-jobs"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-dev-identity"
      principal_id = "00000000-0000-0000-0000-000000000001"
      client_id    = "00000000-0000-0000-0000-000000000002"
    }
  }
  mock_resource "azurerm_storage_account" {
    defaults = {
      id                     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.Storage/storageAccounts/acmedevst000000"
      primary_table_endpoint = "https://acmedevst000000.table.core.windows.net/"
      primary_blob_endpoint  = "https://acmedevst000000.blob.core.windows.net/"
    }
  }
  mock_resource "azurerm_servicebus_namespace" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ServiceBus/namespaces/acme-dev-sb-000000" }
  }
  mock_resource "azurerm_servicebus_queue" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ServiceBus/namespaces/acme-dev-sb-000000/queues/jobs" }
  }
  mock_resource "azurerm_container_app_environment" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.App/managedEnvironments/acme-dev-cae" }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.OperationalInsights/workspaces/acme-dev-background-jobs-logs" }
  }
  mock_resource "azurerm_monitor_action_group" {
    defaults = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.Insights/actionGroups/acme-dev-background-jobs" }
  }
}

variables {
  project     = "acme"
  environment = "dev"
  app_image   = "acmejobs.azurecr.io/background-jobs:0.1.0"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = azurerm_resource_group.this.name == "acme-dev-background-jobs"
    error_message = "resource group must be <project>-<env>-background-jobs"
  }
  assert {
    condition     = azurerm_container_app.api.name == "acme-dev-api" && azurerm_container_app_job.worker.name == "acme-dev-work" && azurerm_container_app_job.scheduler.name == "acme-dev-cron"
    error_message = "API, worker and scheduler must be <project>-<env>-api|work|cron"
  }
  assert {
    condition     = can(regex("^acme-dev-sb-[0-9a-f]{6}$", azurerm_servicebus_namespace.this.name))
    error_message = "Service Bus namespace must be <project>-<env>-sb-<suffix>"
  }
  assert {
    condition     = can(regex("^[a-z0-9]{3,24}$", azurerm_storage_account.this.name))
    error_message = "storage account name must be 3-24 lowercase letters and digits"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition     = length(azurerm_storage_account.this.name) <= 24 && length(azurerm_key_vault.stack.name) <= 24
    error_message = "derived storage account and key vault names must stay within 24 characters"
  }
  assert {
    condition = alltrue([
      for n in [azurerm_container_app.api.name, azurerm_container_app_job.worker.name, azurerm_container_app_job.scheduler.name] :
      can(regex("^[a-z][a-z0-9-]{0,30}[a-z0-9]$", n))
    ])
    error_message = "container app and job names must be 2-32 characters and not end with a hyphen"
  }
  assert {
    condition     = length(azurerm_monitor_action_group.this.short_name) <= 12
    error_message = "action group short name is limited to 12 characters"
  }
}

run "queue_dead_letters_and_deduplicates" {
  command = plan

  assert {
    condition     = azurerm_servicebus_queue.jobs.max_delivery_count == 5
    error_message = "a message must move to the dead-letter subqueue after five deliveries by default"
  }
  assert {
    condition     = azurerm_servicebus_queue.jobs.dead_lettering_on_message_expiration
    error_message = "expired jobs must be dead-lettered, not dropped"
  }
  assert {
    condition     = azurerm_servicebus_queue.jobs.requires_duplicate_detection
    error_message = "duplicate detection (MessageId = job_id) must be on"
  }
  assert {
    condition     = azurerm_monitor_metric_alert.dead_letters.criteria[0].metric_name == "DeadletteredMessages" && azurerm_monitor_metric_alert.dead_letters.criteria[0].threshold == 0
    error_message = "any dead-lettered message must raise an alert"
  }
  assert {
    condition     = azurerm_monitor_metric_alert.dead_letters.criteria[0].dimension[0].values[0] == "jobs"
    error_message = "the dead-letter alert must watch the jobs queue"
  }
  assert {
    condition     = length(azurerm_monitor_action_group.this.email_receiver) == 0
    error_message = "no e-mail receiver unless alert_email is set"
  }
}

run "identities_are_least_privilege" {
  command = apply

  # Distinct identities, so the test can tell who gets which role and which one the scale rule uses.
  override_resource {
    target = azurerm_user_assigned_identity.this["api"]
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-dev-api", principal_id = "00000000-0000-0000-0000-000000000010" }
  }
  override_resource {
    target = azurerm_user_assigned_identity.this["worker"]
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-dev-worker", principal_id = "00000000-0000-0000-0000-000000000011" }
  }
  override_resource {
    target = azurerm_user_assigned_identity.this["scheduler"]
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-dev-scheduler", principal_id = "00000000-0000-0000-0000-000000000012" }
  }
  override_resource {
    target = azurerm_user_assigned_identity.this["scaler"]
    values = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-background-jobs/providers/Microsoft.ManagedIdentity/userAssignedIdentities/acme-dev-scaler", principal_id = "00000000-0000-0000-0000-000000000013" }
  }

  # Exactly these data-plane grants, and no other role assignment besides the encryption identity's.
  assert {
    condition = { for k, g in azurerm_role_assignment.runtime : k => g.role_definition_name } == {
      api-queue-send       = "Azure Service Bus Data Sender"
      api-status           = "Storage Table Data Contributor"
      worker-queue-receive = "Azure Service Bus Data Receiver"
      worker-status        = "Storage Table Data Contributor"
      worker-results       = "Storage Blob Data Contributor"
      scheduler-queue-send = "Azure Service Bus Data Sender"
      scaler-queue-length  = "Azure Service Bus Data Owner"
    }
    error_message = "each identity must get only its own roles"
  }
  assert {
    condition = alltrue([
      for k, g in azurerm_role_assignment.runtime : endswith(g.scope, "/queues/jobs") if strcontains(g.role_definition_name, "Service Bus")
    ])
    error_message = "Service Bus roles must be scoped to the jobs queue, never the namespace"
  }
  assert {
    condition = (
      endswith(azurerm_role_assignment.runtime["worker-results"].scope, "/blobServices/default/containers/results") &&
      endswith(azurerm_role_assignment.runtime["api-status"].scope, "/tableServices/default/tables/jobs")
    )
    error_message = "storage roles must be scoped to the results container and the status table"
  }
  assert {
    condition = (
      azurerm_role_assignment.runtime["api-queue-send"].principal_id != azurerm_role_assignment.runtime["worker-queue-receive"].principal_id &&
      azurerm_role_assignment.runtime["scaler-queue-length"].principal_id != azurerm_role_assignment.runtime["worker-queue-receive"].principal_id
    )
    error_message = "producer, worker and scaler must be different identities"
  }
  assert {
    condition     = azurerm_container_app_job.worker.event_trigger_config[0].scale[0].rules[0].identity_id == azurerm_user_assigned_identity.this["scaler"].id
    error_message = "KEDA must read the queue length with the scaler identity, not the worker's"
  }
  assert {
    condition     = length(azurerm_role_assignment.acr_pull) == 0
    error_message = "no AcrPull grants without a registry"
  }
}

run "workers_scale_to_zero_and_are_bounded" {
  command = plan

  assert {
    condition     = azurerm_container_app_job.worker.event_trigger_config[0].scale[0].min_executions == 0
    error_message = "the worker must not run while the queue is empty"
  }
  assert {
    condition     = azurerm_container_app_job.worker.event_trigger_config[0].scale[0].max_executions == 10
    error_message = "max executions must cap the worker by default"
  }
  assert {
    condition     = azurerm_container_app_job.worker.event_trigger_config[0].scale[0].rules[0].custom_rule_type == "azure-servicebus"
    error_message = "the worker must scale on the Service Bus queue length"
  }
  assert {
    condition     = azurerm_container_app.api.template[0].min_replicas == 0
    error_message = "the API scales to zero by default"
  }
  assert {
    condition     = azurerm_container_app_job.scheduler.schedule_trigger_config[0].cron_expression == "0 2 * * *"
    error_message = "the scheduler must run on its cron expression"
  }
  assert {
    condition     = !anytrue([for e in azurerm_container_app_job.worker.template[0].container[0].env : can(regex("(?i)connection|key|secret|password", e.name))])
    error_message = "no connection strings or keys in the worker environment"
  }
}

run "data_is_keyless_and_encrypted_with_the_stack_key" {
  command = plan

  assert {
    condition     = azurerm_servicebus_namespace.this.local_auth_enabled == false && azurerm_servicebus_namespace.this.minimum_tls_version == "1.2"
    error_message = "Service Bus must accept Entra ID only (no SAS keys) and TLS 1.2+"
  }
  assert {
    condition     = azurerm_storage_account.this.shared_access_key_enabled == false
    error_message = "shared keys must be disabled on the storage account"
  }
  assert {
    condition     = length(azurerm_storage_account.this.customer_managed_key) == 1 && azurerm_storage_account.this.table_encryption_key_type == "Account"
    error_message = "results and the status table must be encrypted with the stack key"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.key_type == "RSA-HSM" && azurerm_key_vault.stack.purge_protection_enabled
    error_message = "the stack key must be HSM-protected in a purge-protected vault"
  }
  assert {
    condition     = azurerm_key_vault_key.stack.rotation_policy[0].automatic[0].time_after_creation == "P365D"
    error_message = "the stack key must rotate yearly"
  }
  assert {
    condition     = azurerm_storage_management_policy.results.rule[0].actions[0].base_blob[0].delete_after_days_since_modification_greater_than == 30
    error_message = "results must expire"
  }
}

run "production_protections" {
  command = plan

  variables {
    environment              = "prod"
    deletion_protection      = true
    storage_replication_type = "ZRS"
    alert_email              = "oncall@example.com"
  }

  assert {
    condition     = length(azurerm_management_lock.data) == 2
    error_message = "deletion_protection must lock the Service Bus namespace and the storage account"
  }
  assert {
    condition     = length(azurerm_monitor_action_group.this.email_receiver) == 1
    error_message = "alert_email must receive the alerts"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project             = "Acme_Corp"
    app_image           = "background-jobs"
    queue_lock_duration = "PT10M"
  }

  expect_failures = [var.project, var.app_image, var.queue_lock_duration]
}
