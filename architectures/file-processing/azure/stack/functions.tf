# Two Flex Consumption apps, each with its own plan, host storage account and identity:
#   api       - HTTP: issues user delegation SAS for incoming/<tenant>/<file id> and reports status.
#   processor - queue trigger on scan results: moves the blob out of incoming, runs OCR, writes the result.
# Separate host accounts matter: an identity that can write a host account can replace that app's code.
# Code is published separately (func azure functionapp publish / CI) so the platform builds the Python
# dependencies; Terraform owns the infrastructure only.

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds rebuildable code packages and host leases only
resource "azurerm_storage_account" "host" {
  for_each = local.apps

  name                     = "${substr(local.compact, 0, 12)}${each.value.short}${local.suffix}"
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
  queue_encryption_key_type         = "Account"
  table_encryption_key_type         = "Account"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.encryption.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.stack.versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.encryption.id
  }

  blob_properties {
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
  # checkov:skip=CKV_AZURE_35:Flex Consumption without VNet integration reaches its storage over the public endpoint; access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: private endpoints come with VNet integration.
  # checkov:skip=CKV_AZURE_33:The host keeps leases in blobs; no queues are used in this account.
  # checkov:skip=CKV_AZURE_206:Holds only a rebuildable code package and host leases; ZRS in prod via storage_replication_type, geo-replication buys nothing.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package only
resource "azurerm_storage_container" "package" {
  for_each = local.apps

  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.host[each.key].id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs the shared key this account disables.
}

resource "azurerm_service_plan" "function" {
  for_each = local.apps

  name                = "${local.name}-${each.key}-plan"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption: one app per plan
  tags                = var.tags

  # checkov:skip=CKV_AZURE_212:Flex Consumption allocates instances on demand; there is no fixed worker count to set.
  # checkov:skip=CKV_AZURE_225:Zone redundancy for Flex Consumption is only offered in some regions; set zone_balancing_enabled where yours supports it.
}

locals {
  host_settings = {
    for k, v in local.apps : k => {
      AZURE_CLIENT_ID                           = azurerm_user_assigned_identity.app[k].client_id
      AzureWebJobsStorage__accountName          = azurerm_storage_account.host[k].name
      AzureWebJobsStorage__credential           = "managedidentity"
      AzureWebJobsStorage__clientId             = azurerm_user_assigned_identity.app[k].client_id
      APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD;ClientId=${azurerm_user_assigned_identity.app[k].client_id}"
    }
  }
}

resource "azurerm_function_app_flex_consumption" "api" {
  name                = "${local.name}-api-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.function["api"].id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = var.api_instance_memory_mb
  maximum_instance_count = var.api_max_instances
  http_concurrency       = 16

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.host["api"].primary_blob_endpoint}${azurerm_storage_container.package["api"].name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.app["api"].id

  https_only                                     = true
  public_network_access_enabled                  = true # the API is the entry point
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app["api"].id]
  }

  app_settings = merge(local.host_settings["api"], {
    UPLOADS_ACCOUNT_NAME   = azurerm_storage_account.uploads.name
    UPLOADS_BLOB_URL       = azurerm_storage_account.uploads.primary_blob_endpoint
    INCOMING_CONTAINER     = azurerm_storage_container.incoming.name
    FILES_TABLE_URL        = azurerm_storage_account.files.primary_table_endpoint
    FILES_TABLE            = azurerm_storage_table.files.name
    ALLOWED_CONTENT_TYPES  = join(",", local.allowed_content_types)
    MAX_UPLOAD_MB          = tostring(var.max_upload_mb)
    UPLOAD_URL_TTL_SECONDS = tostring(var.upload_url_ttl_seconds)
    AUTH_ENABLED           = tostring(var.api_auth_client_id != null)
  })

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true

    dynamic "cors" {
      for_each = length(var.cors_allowed_origins) > 0 ? [1] : []
      content {
        allowed_origins = var.cors_allowed_origins
      }
    }
  }

  # With api_auth_client_id set, App Service authentication validates Entra ID tokens before the code runs
  # and passes the caller's object ID in X-MS-CLIENT-PRINCIPAL-ID, which becomes the tenant prefix.
  dynamic "auth_settings_v2" {
    for_each = var.api_auth_client_id == null ? [] : [var.api_auth_client_id]
    content {
      auth_enabled           = true
      require_authentication = true
      require_https          = true
      unauthenticated_action = "Return401"
      default_provider       = "azureactivedirectory"

      active_directory_v2 {
        client_id            = auth_settings_v2.value
        tenant_auth_endpoint = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
        allowed_audiences    = [auth_settings_v2.value, "api://${auth_settings_v2.value}"]
      }

      login {
        token_store_enabled = false
      }
    }
  }

  depends_on = [azurerm_role_assignment.host_storage, azurerm_role_assignment.telemetry]
}

resource "azurerm_function_app_flex_consumption" "processor" {
  name                = "${local.name}-proc-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.function["processor"].id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = var.processor_instance_memory_mb
  maximum_instance_count = var.processor_max_instances

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.host["processor"].primary_blob_endpoint}${azurerm_storage_container.package["processor"].name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.app["processor"].id

  https_only                                     = true
  public_network_access_enabled                  = true # the deployment (SCM) endpoint must stay reachable for publishing
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app["processor"].id]
  }

  app_settings = merge(local.host_settings["processor"], {
    # Identity-based connection for the queue trigger (connection = "ScanResults").
    ScanResults__queueServiceUri = azurerm_storage_account.files.primary_queue_endpoint
    ScanResults__credential      = "managedidentity"
    ScanResults__clientId        = azurerm_user_assigned_identity.app["processor"].client_id
    SCAN_RESULTS_QUEUE           = azurerm_storage_queue.scan_results["scan-results"].name

    UPLOADS_BLOB_URL  = azurerm_storage_account.uploads.primary_blob_endpoint
    FILES_BLOB_URL    = azurerm_storage_account.files.primary_blob_endpoint
    FILES_TABLE_URL   = azurerm_storage_account.files.primary_table_endpoint
    FILES_TABLE       = azurerm_storage_table.files.name
    DOCINTEL_ENDPOINT = azurerm_cognitive_account.docintel.endpoint
    MAX_UPLOAD_MB     = tostring(var.max_upload_mb)
  })

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true
    ip_restriction_default_action          = "Deny" # queue-triggered only: nothing may call the app over HTTP
  }

  depends_on = [azurerm_role_assignment.host_storage, azurerm_role_assignment.telemetry]
}
