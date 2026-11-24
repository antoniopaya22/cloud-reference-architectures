# Runs offline: `terraform test` in stack/ needs no Azure subscription.
mock_provider "azurerm" {
  # Resource IDs that role assignment scopes are built from.
  mock_resource "azurerm_storage_account" {
    override_during = plan
    defaults        = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-file-processing/providers/Microsoft.Storage/storageAccounts/acmedevmock" }
  }
  mock_resource "azurerm_cognitive_account" {
    override_during = plan
    defaults        = { id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/acme-dev-file-processing/providers/Microsoft.CognitiveServices/accounts/acme-dev-docintel" }
  }
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000000"
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "00000000-0000-0000-0000-000000000000"
      client_id       = "00000000-0000-0000-0000-000000000000"
    }
  }
}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention_and_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition     = azurerm_resource_group.this.name == "acme-payments-platfrm-production-file-processing"
    error_message = "resource group must be <project>-<env>-file-processing"
  }
  assert {
    condition = alltrue([
      for n in concat(
        [azurerm_storage_account.uploads.name, azurerm_storage_account.files.name],
        [for a in azurerm_storage_account.host : a.name],
      ) : can(regex("^[a-z0-9]{3,24}$", n))
    ])
    error_message = "storage account names must be 3-24 lowercase letters and digits, even for long project names"
  }
  assert {
    condition     = length(azurerm_key_vault.stack.name) <= 24
    error_message = "key vault name must stay within 24 characters"
  }
  assert {
    condition     = can(regex("^acme-payments-platfrm-production-api-[0-9a-f]{6}$", azurerm_function_app_flex_consumption.api.name))
    error_message = "API app must be <project>-<env>-api-<suffix>"
  }
}

run "storage_is_keyless_and_encrypted_with_the_stack_key" {
  command = plan

  assert {
    condition = alltrue([
      for a in concat([azurerm_storage_account.uploads, azurerm_storage_account.files], values(azurerm_storage_account.host)) :
      a.shared_access_key_enabled == false && a.infrastructure_encryption_enabled && length(a.customer_managed_key) == 1
    ])
    error_message = "every storage account must disable shared keys and use infrastructure encryption plus the stack key"
  }
  assert {
    condition     = azurerm_storage_account.files.table_encryption_key_type == "Account" && azurerm_storage_account.files.queue_encryption_key_type == "Account"
    error_message = "the results table and the scan-results queue must be covered by the customer-managed key"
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
    condition     = azurerm_cognitive_account.docintel.local_auth_enabled == false && azurerm_cognitive_account.docintel.kind == "FormRecognizer"
    error_message = "Document Intelligence must accept Entra ID tokens only"
  }
}

run "malware_scanning_is_the_gate" {
  command = plan

  assert {
    condition     = azurerm_security_center_storage_defender.uploads.malware_scanning_on_upload_enabled
    error_message = "on-upload malware scanning must be enabled on the uploads account"
  }
  assert {
    condition     = azurerm_security_center_storage_defender.uploads.malware_scanning_on_upload_cap_gb_per_month == 100
    error_message = "scanning must be capped per month by default"
  }
  assert {
    condition     = azurerm_eventgrid_event_subscription.scan_results.included_event_types == tolist(["Microsoft.Security.MalwareScanningResult"])
    error_message = "the processor must be fed by scan verdicts, not by blob-created events"
  }
  assert {
    condition     = endswith(azurerm_eventgrid_event_subscription.scan_results.subject_filter[0].subject_begins_with, "/containers/incoming/blobs/")
    error_message = "only verdicts for the incoming container may reach the processor"
  }
  assert {
    condition     = length(azurerm_eventgrid_event_subscription.scan_results.storage_blob_dead_letter_destination) == 1
    error_message = "undeliverable verdicts must be dead-lettered, not dropped"
  }
}

run "uploads_expire_and_browsers_can_put" {
  command = plan

  variables {
    cors_allowed_origins = ["https://app.example.com"]
  }

  assert {
    condition     = azurerm_storage_management_policy.uploads.rule[0].actions[0].base_blob[0].delete_after_days_since_creation_greater_than == 2
    error_message = "unconfirmed or unscanned uploads must be deleted from incoming after incoming_retention_days"
  }
  assert {
    condition     = contains(azurerm_storage_management_policy.files.rule[0].filters[0].prefix_match, "quarantine/")
    error_message = "the quarantine container must expire"
  }
  assert {
    condition     = azurerm_storage_account.uploads.blob_properties[0].cors_rule[0].allowed_methods == tolist(["PUT", "OPTIONS"])
    error_message = "browsers may only PUT into the uploads account"
  }
  assert {
    condition     = length(azurerm_storage_account.files.blob_properties[0].cors_rule) == 0
    error_message = "the files account must not be reachable from browsers"
  }
}

run "api_can_only_create_blobs_in_incoming" {
  command = plan

  assert {
    condition = toset(azurerm_role_definition.blob_create.permissions[0].data_actions) == toset([
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
    ])
    error_message = "the create role must hold blob write/add only (a delegation SAS never exceeds the signer's RBAC)"
  }
  assert {
    condition     = endswith(azurerm_role_assignment.blob_create["api_incoming"].scope, "/blobServices/default/containers/incoming")
    error_message = "the API may create blobs in the incoming container only"
  }
  assert {
    condition     = azurerm_role_assignment.data["api_delegator"].role_definition_name == "Storage Blob Delegator" && azurerm_role_assignment.data["api_delegator"].scope == azurerm_storage_account.uploads.id
    error_message = "the API signs user delegation SAS on the uploads account only"
  }
  assert {
    condition     = length([for k, r in local.data_roles : k if r.principal == "api" && strcontains(r.role, "Blob Data")]) == 0
    error_message = "the API must not read, list or delete blobs"
  }
}

run "processor_is_least_privilege" {
  command = plan

  assert {
    condition     = length([for k, r in local.data_roles : k if r.principal == "processor" && r.role == "Storage Blob Delegator"]) == 0
    error_message = "the processor must not be able to mint SAS tokens"
  }
  assert {
    condition     = endswith(azurerm_role_assignment.blob_create["processor_quarantine"].scope, "/containers/quarantine")
    error_message = "the processor may only write into quarantine, never read it"
  }
  assert {
    condition     = length([for k, r in local.data_roles : k if r.principal == "processor" && strcontains(r.scope, "/containers/quarantine")]) == 0
    error_message = "no read role on the quarantine container for the processor"
  }
  assert {
    condition     = endswith(azurerm_role_assignment.data["processor_table"].scope, "/tableServices/default/tables/files")
    error_message = "table access must be scoped to the files table"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.processor.site_config[0].ip_restriction_default_action == "Deny"
    error_message = "the queue-triggered processor must not accept HTTP traffic"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.processor.maximum_instance_count == 4
    error_message = "the processor must be capped to protect Document Intelligence quotas"
  }
}

run "production_protections_and_auth" {
  command = plan

  variables {
    environment         = "prod"
    deletion_protection = true
    api_auth_client_id  = "11111111-1111-1111-1111-111111111111"
    alert_email         = "oncall@example.com"
  }

  assert {
    condition     = length(azurerm_management_lock.files) == 1
    error_message = "deletion_protection must lock the files account"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.api.auth_settings_v2[0].require_authentication
    error_message = "with api_auth_client_id the API must require Entra ID tokens"
  }
  assert {
    condition     = azurerm_function_app_flex_consumption.api.app_settings["AUTH_ENABLED"] == "true"
    error_message = "the API must only trust the principal header when authentication is on"
  }
  assert {
    condition     = length(azurerm_monitor_action_group.alerts.email_receiver) == 1
    error_message = "alert_email must receive the alerts"
  }
}

run "rejects_bad_inputs" {
  command = plan

  variables {
    project                = "Acme_Corp"
    upload_url_ttl_seconds = 86400
    max_upload_mb          = 0
  }

  expect_failures = [var.project, var.upload_url_ttl_seconds, var.max_upload_mb]
}
