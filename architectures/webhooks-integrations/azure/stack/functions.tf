# Two Function Apps on Flex Consumption: the receiver (HTTP trigger, public) and the processor (Service Bus
# trigger, no inbound). Each has its own plan, storage account, identity and instance cap.
# Code is published separately from src/<app> (func azure functionapp publish / CI).

# Storage owned by each app: deployment package and Functions host state. No shared keys, stack key encryption.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package and host leases only
resource "azurerm_storage_account" "app" {
  for_each = local.apps

  name                     = "${substr(local.compact, 0, 13)}${each.value.short}${local.suffix}"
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
  # checkov:skip=CKV2_AZURE_33:Same as above: private endpoints come with VNet integration (see README).
  # checkov:skip=CKV_AZURE_33:Queue service is not used: the processor's trigger is Service Bus.
  # checkov:skip=CKV_AZURE_206:Holds only a rebuildable code package and host leases; ZRS in prod via storage_replication_type, geo-replication buys nothing.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package only
resource "azurerm_storage_container" "package" {
  for_each = local.apps

  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.app[each.key].id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs the shared key this account disables.
}

resource "azurerm_service_plan" "app" {
  for_each = local.apps

  name                = "${local.name}-${each.key}-plan"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1" # Flex Consumption
  tags                = var.tags

  # checkov:skip=CKV_AZURE_212:Flex Consumption allocates instances on demand; there is no fixed worker count to set.
  # checkov:skip=CKV_AZURE_225:Zone redundancy for Flex Consumption is only offered in some regions; set zone_balancing_enabled where yours supports it.
}

locals {
  # Settings every app needs: its identity, host storage through that identity, telemetry through Entra ID.
  common_settings = {
    for k in keys(local.apps) : k => {
      AZURE_CLIENT_ID  = azurerm_user_assigned_identity.app[k].client_id
      COSMOS_ENDPOINT  = azurerm_cosmosdb_account.this.endpoint
      COSMOS_DATABASE  = azurerm_cosmosdb_sql_database.webhooks.name
      COSMOS_CONTAINER = azurerm_cosmosdb_sql_container.inbox.name
      QUEUE_NAME       = azurerm_servicebus_queue.webhooks.name

      AzureWebJobsStorage__accountName = azurerm_storage_account.app[k].name
      AzureWebJobsStorage__credential  = "managedidentity"
      AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.app[k].client_id

      APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD;ClientId=${azurerm_user_assigned_identity.app[k].client_id}"
    }
  }

  app_settings = {
    receiver = {
      KEY_VAULT_URI               = azurerm_key_vault.stack.vault_uri
      SIGNING_SECRETS             = jsonencode(local.secret_names) # provider → secret name; nothing else is readable
      SIGNATURE_TOLERANCE_SECONDS = tostring(var.signature_tolerance_seconds)
      MAX_BODY_BYTES              = "262144"
      SERVICEBUS_NAMESPACE        = local.servicebus
    }
    processor = {
      TARGET_URL                = var.target_url == null ? "" : var.target_url # empty: the effect is a log line
      TARGET_TIMEOUT_SECONDS    = tostring(var.target_timeout_seconds)
      TARGET_MAX_ATTEMPTS       = tostring(var.target_max_attempts)
      BREAKER_FAILURE_THRESHOLD = "5"
      BREAKER_COOLDOWN_SECONDS  = "60"

      # Identity-based Service Bus connection used by the trigger (no connection string).
      ServiceBusConnection__fullyQualifiedNamespace = local.servicebus
      ServiceBusConnection__credential              = "managedidentity"
      ServiceBusConnection__clientId                = azurerm_user_assigned_identity.app["processor"].client_id
    }
  }

  instance_memory = {
    receiver  = var.receiver_instance_memory_mb
    processor = var.processor_instance_memory_mb
  }
  max_instances = {
    receiver  = var.receiver_max_instances
    processor = var.processor_max_instances
  }
}

resource "azurerm_function_app_flex_consumption" "app" {
  for_each = local.apps

  name                = "${local.name}-${each.key}-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.app[each.key].id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = local.instance_memory[each.key]
  maximum_instance_count = local.max_instances[each.key]
  http_concurrency       = each.key == "receiver" ? var.receiver_http_concurrency : null

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.app[each.key].primary_blob_endpoint}${azurerm_storage_container.package[each.key].name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.app[each.key].id

  https_only                                     = true
  public_network_access_enabled                  = true # receiver: the webhook endpoint; processor: deployment (SCM) only, see ip_restriction below
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app[each.key].id]
  }

  app_settings = merge(local.common_settings[each.key], local.app_settings[each.key])

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true

    # The receiver is the public entry point: the HMAC signature is its authentication. The processor is
    # triggered by Service Bus only, so nothing may call it.
    ip_restriction_default_action     = each.key == "receiver" ? "Allow" : "Deny"
    scm_use_main_ip_restriction       = false
    scm_ip_restriction_default_action = "Allow"
  }

  depends_on = [
    azurerm_role_assignment.host_storage,
    azurerm_role_assignment.telemetry,
    azurerm_role_assignment.queue,
  ]

  # checkov:skip=CKV_AZURE_221:The receiver is the public webhook endpoint by design (signature-verified); the processor's endpoint serves deployment only (SCM, Entra ID, basic auth off) and denies all inbound.
}
