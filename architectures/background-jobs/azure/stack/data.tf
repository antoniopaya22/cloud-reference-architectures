# One storage account for the job data: results as blobs, job status in a table.
# No shared keys: every reader and writer authenticates with its identity, with a role on one container or table.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # deletion_protection puts a CanNotDelete lock per environment; prevent_destroy cannot vary per environment
resource "azurerm_storage_account" "this" {
  name                     = "${substr(local.compact, 0, 14)}st${local.suffix}"
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_replication_type = var.storage_replication_type
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  cross_tenant_replication_enabled  = false
  infrastructure_encryption_enabled = true
  # Tables and queues on the account key (the customer-managed key below), not the service-managed one.
  table_encryption_key_type = "Account"
  queue_encryption_key_type = "Account"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.stack.versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  blob_properties {
    versioning_enabled = true

    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }

  sas_policy {
    expiration_period = "0.01:00:00"
  }

  depends_on = [azurerm_role_assignment.encryption_key]

  # checkov:skip=CKV_AZURE_43:Name is derived from project, environment and a suffix; tests assert it is 3-24 lowercase letters and digits.
  # checkov:skip=CKV_AZURE_35:Container Apps on the Consumption profile without a VNet reach storage over the public endpoint; access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: private endpoints come with a VNet-integrated environment.
  # checkov:skip=CKV_AZURE_33:The queue service is not used; jobs travel on Service Bus.
  # checkov:skip=CKV_AZURE_206:Results are reproducible by re-running the job; ZRS in prod via storage_replication_type, geo-replication buys little.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_storage_container" "results" {
  name                  = local.results_name
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs the shared key this account disables.
}

# Job status: one entity per job (PartitionKey = job_id). Point reads by id are all the API needs.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the account lock (deletion_protection)
resource "azurerm_storage_table" "jobs" {
  name               = local.table_name
  storage_account_id = azurerm_storage_account.this.id

  # checkov:skip=CKV2_AZURE_20:Table reads are logged by the table service diagnostic setting (monitoring.tf); the check wants classic Storage Analytics logging, which needs the shared key this account disables.
}

# Results are temporary output: old versions go after a week and results after results_retention_days.
resource "azurerm_storage_management_policy" "results" {
  storage_account_id = azurerm_storage_account.this.id

  rule {
    name    = "expire-results"
    enabled = true

    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${local.results_name}/"]
    }

    actions {
      base_blob {
        delete_after_days_since_modification_greater_than = var.results_retention_days
      }
      version {
        delete_after_days_since_creation = 7
      }
    }
  }
}
