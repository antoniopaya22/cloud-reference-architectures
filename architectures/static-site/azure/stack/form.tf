# The contact form: Azure Functions (Flex Consumption, Python) on /api/* behind Front Door.

resource "azurerm_user_assigned_identity" "form" {
  name                = "${local.name}-form"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

# Storage account owned by the function: deployment package, Functions host state and the submissions.
# No shared keys: the host, the platform and the code reach it with the function's identity.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # code package and host state are rebuildable; submissions are covered by the prod delete lock.
resource "azurerm_storage_account" "function" {
  name                     = local.fn_storage_name
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_replication_type = var.function_storage_replication_type
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  cross_tenant_replication_enabled  = false
  local_user_enabled                = false
  infrastructure_encryption_enabled = true

  blob_properties {
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }

  sas_policy {
    expiration_period = "00.01:00:00"
  }

  # checkov:skip=CKV_AZURE_43:Name is derived from project, environment and a suffix; tests assert it is 3-24 lowercase letters and digits.
  # checkov:skip=CKV_AZURE_35:Flex Consumption without VNet integration reaches its storage over the public endpoint; access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: private endpoints come with VNet integration (see README).
  # checkov:skip=CKV_AZURE_33:Queue service is not used by an HTTP-only function app.
  # checkov:skip=CKV_AZURE_206:Code package, host leases and short-lived submissions; ZRS in prod via function_storage_replication_type, geo-replication buys nothing.
  # checkov:skip=CKV2_AZURE_1:Microsoft-managed keys plus infrastructure encryption; a customer-managed key needs a Premium vault and an HSM key, see serverless-api for that pattern.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package only
resource "azurerm_storage_container" "deployments" {
  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.function.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting below; the check wants Storage Insights, which needs the shared key this account disables.
}

# One JSON blob per accepted form; deleted after submission_retention_days.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # covered by the prod resource group delete lock and 7-day container soft delete.
resource "azurerm_storage_container" "submissions" {
  name                  = "submissions"
  storage_account_id    = azurerm_storage_account.function.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting below; the check wants Storage Insights, which needs the shared key this account disables.
}

resource "azurerm_storage_management_policy" "function" {
  storage_account_id = azurerm_storage_account.function.id

  rule {
    name    = "expire-submissions"
    enabled = true

    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["${azurerm_storage_container.submissions.name}/"]
    }

    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = var.submission_retention_days
      }
    }
  }
}

resource "azurerm_service_plan" "form" {
  name                = "${local.name}-form-plan"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption
  tags                = var.tags

  # checkov:skip=CKV_AZURE_212:Flex Consumption allocates instances on demand; there is no fixed worker count to set.
  # checkov:skip=CKV_AZURE_225:Zone redundancy for Flex Consumption is only offered in some regions; set zone_balancing_enabled where yours supports it.
}

# Code is deployed separately (func azure functionapp publish / CI) so the Python dependencies are built
# remotely by the platform; Terraform owns the infrastructure only.
resource "azurerm_function_app_flex_consumption" "form" {
  name                = "${local.name}-form-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.form.id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = var.function_instance_memory_mb
  maximum_instance_count = var.function_max_instances # a spam wave cannot scale the form (or the bill) past this
  http_concurrency       = 16

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.function.primary_blob_endpoint}${azurerm_storage_container.deployments.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.form.id

  https_only                                     = true
  public_network_access_enabled                  = true # code is published from deployer_ip_ranges; the site admits only this Front Door
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.form.id]
  }

  # Names and settings only: the HMAC key is read from Key Vault at runtime.
  app_settings = {
    AZURE_CLIENT_ID           = azurerm_user_assigned_identity.form.client_id
    KEY_VAULT_URI             = azurerm_key_vault.this.vault_uri
    HMAC_SECRET_NAME          = azurerm_key_vault_secret.hmac.name
    SUBMISSIONS_BLOB_ENDPOINT = azurerm_storage_account.function.primary_blob_endpoint
    SUBMISSIONS_CONTAINER     = azurerm_storage_container.submissions.name
    CHALLENGE_MAX_NUMBER      = tostring(var.challenge_max_number)
    ALLOWED_ORIGINS           = join(",", local.allowed_origins)

    AzureWebJobsStorage__accountName = azurerm_storage_account.function.name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.form.client_id

    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD;ClientId=${azurerm_user_assigned_identity.form.client_id}"
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true

    # Only this Front Door profile: its backend service tag AND its own X-Azure-FDID (the tag alone covers
    # every Front Door customer).
    ip_restriction_default_action = "Deny"
    ip_restriction {
      name        = "front-door-${local.name}"
      priority    = 100
      action      = "Allow"
      service_tag = "AzureFrontDoor.Backend"
      headers = [{
        x_azure_fdid      = [azurerm_cdn_frontdoor_profile.this.resource_guid]
        x_fd_health_probe = []
        x_forwarded_for   = []
        x_forwarded_host  = []
      }]
    }

    # Code publishing (Kudu/OneDeploy) only from the deployer's ranges.
    scm_use_main_ip_restriction       = false
    scm_ip_restriction_default_action = "Deny"
    dynamic "scm_ip_restriction" {
      for_each = var.deployer_ip_ranges
      content {
        name       = "deployer-${scm_ip_restriction.key}"
        priority   = 100 + scm_ip_restriction.key
        action     = "Allow"
        ip_address = strcontains(scm_ip_restriction.value, "/") ? scm_ip_restriction.value : "${scm_ip_restriction.value}/32"
      }
    }
  }

  depends_on = [azurerm_role_assignment.form]
}

# What the form's identity may do: run its host on its own storage account (which includes writing
# submissions), read its one secret, send telemetry.
resource "azurerm_role_assignment" "form" {
  for_each = {
    host-storage = { scope = azurerm_storage_account.function.id, role = "Storage Blob Data Owner" }
    hmac-secret  = { scope = azurerm_key_vault_secret.hmac.resource_versionless_id, role = "Key Vault Secrets User" }
    telemetry    = { scope = azurerm_application_insights.this.id, role = "Monitoring Metrics Publisher" }
  }

  scope                = each.value.scope
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.form.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_monitor_diagnostic_setting" "function" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_function_app_flex_consumption.form.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "FunctionAppLogs"
  }
}

resource "azurerm_monitor_diagnostic_setting" "function_blobs" {
  name                       = "to-log-analytics"
  target_resource_id         = "${azurerm_storage_account.function.id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "StorageRead"
  }
  enabled_log {
    category = "StorageWrite"
  }
  enabled_log {
    category = "StorageDelete"
  }
}
