# Storage account owned by the function: deployment package container and Functions host state.
# No shared keys: the host and the platform reach it with the function's identity.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package and host leases only
resource "azurerm_storage_account" "function" {
  name                     = "${substr(local.compact, 0, 14)}fn${local.suffix}"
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
  # checkov:skip=CKV_AZURE_33:Queue service is not used by an HTTP-only function app.
  # checkov:skip=CKV_AZURE_206:Holds only a rebuildable code package and host leases; ZRS in prod via storage_replication_type, geo-replication buys nothing.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package only
resource "azurerm_storage_container" "deployments" {
  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.function.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs the shared key this account disables.
}

resource "azurerm_service_plan" "function" {
  name                = "${local.name}-api-plan"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption
  tags                = var.tags

  # checkov:skip=CKV_AZURE_212:Flex Consumption allocates instances on demand; there is no fixed worker count to set.
  # checkov:skip=CKV_AZURE_225:Zone redundancy for Flex Consumption is only offered in some regions; set zone_balancing_enabled where yours supports it.
}

# Code is deployed separately (func azure functionapp publish / CI) so the Python dependencies
# are built remotely by the platform; Terraform owns the infrastructure only.
resource "azurerm_function_app_flex_consumption" "api" {
  name                = "${local.name}-api-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.function.id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = var.function_instance_memory_mb
  maximum_instance_count = var.function_max_instances
  http_concurrency       = var.function_http_concurrency

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.function.primary_blob_endpoint}${azurerm_storage_container.deployments.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.function.id

  https_only                                     = true
  public_network_access_enabled                  = true # API Management Consumption has no VNet; Entra ID auth below guards the app
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.function.id]
  }

  app_settings = {
    COSMOS_ENDPOINT  = azurerm_cosmosdb_account.this.endpoint
    COSMOS_DATABASE  = azurerm_cosmosdb_sql_database.items.name
    COSMOS_CONTAINER = azurerm_cosmosdb_sql_container.items.name
    AZURE_CLIENT_ID  = azurerm_user_assigned_identity.function.client_id

    AzureWebJobsStorage__accountName = azurerm_storage_account.function.name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.function.client_id

    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD;ClientId=${azurerm_user_assigned_identity.function.client_id}"
  }

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true
  }

  # Only API Management's identity gets in: Entra ID token for this app, issued to the gateway identity.
  auth_settings_v2 {
    auth_enabled           = true
    require_authentication = true
    require_https          = true
    unauthenticated_action = "Return401"
    default_provider       = "azureactivedirectory"

    active_directory_v2 {
      client_id            = azuread_application.api.client_id
      tenant_auth_endpoint = "https://login.microsoftonline.com/${data.azurerm_client_config.current.tenant_id}/v2.0"
      allowed_audiences    = [azuread_application.api.client_id]
      allowed_applications = [azurerm_user_assigned_identity.gateway.client_id]
    }

    login {
      token_store_enabled = false
    }
  }

  depends_on = [azurerm_role_assignment.function_storage, azurerm_role_assignment.telemetry]
}

# Entra ID application that represents the function app as an API (token audience).
# Creating it needs Microsoft Graph Application.ReadWrite.OwnedBy for the deploying identity.
resource "azuread_application" "api" {
  display_name     = "${local.name}-serverless-api"
  sign_in_audience = "AzureADMyOrg"
  owners           = [data.azurerm_client_config.current.object_id]

  api {
    requested_access_token_version = 2
  }
}

resource "azuread_service_principal" "api" {
  client_id = azuread_application.api.client_id
  owners    = [data.azurerm_client_config.current.object_id]
}
