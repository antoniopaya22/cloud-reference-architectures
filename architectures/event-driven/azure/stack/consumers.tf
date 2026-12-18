# Three consumers, three Function Apps on Flex Consumption. Each has its own plan (Flex hosts one app per
# plan), identity, instance cap and storage account, and reads only its own Service Bus subscription.
# Code is published separately from src/<consumer> (func azure functionapp publish / CI).

# Storage owned by each consumer: deployment package, Functions host state and, for billing and
# notifications, the table that makes the consumer idempotent. No shared keys, stack key encryption.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # billing charges are protected by the resource group lock in prod
resource "azurerm_storage_account" "consumer" {
  for_each = local.consumers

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
  table_encryption_key_type         = "Account" # tables are covered by the customer-managed key too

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
  # checkov:skip=CKV_AZURE_33:Queue service is not used: the trigger is Service Bus.
  # checkov:skip=CKV_AZURE_206:Host state and idempotency markers; ZRS in prod via storage_replication_type, geo-replication buys nothing for them.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds a rebuildable code package only
resource "azurerm_storage_container" "package" {
  for_each = local.consumers

  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.consumer[each.key].id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads are logged by the blob service diagnostic setting (monitoring.tf); the check wants Storage Insights, which needs the shared key this account disables.
}

# Idempotency: billing records one charge per event ID, notifications one marker per event ID.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the resource group lock in prod
resource "azurerm_storage_table" "processed" {
  for_each = { billing = "charges", notifications = "sent" }

  name               = each.value
  storage_account_id = azurerm_storage_account.consumer[each.key].id

  # checkov:skip=CKV2_AZURE_20:Table reads and writes are logged by the table service diagnostic setting (monitoring.tf); the check wants Storage Analytics logging, which needs the shared key this account disables.
}

resource "azurerm_service_plan" "consumer" {
  for_each = local.consumers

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
  # What each consumer writes to, on top of the settings they all share.
  consumer_settings = {
    billing = {
      TABLE_ENDPOINT = azurerm_storage_account.consumer["billing"].primary_table_endpoint
      TABLE_NAME     = azurerm_storage_table.processed["billing"].name
    }
    notifications = {
      TABLE_ENDPOINT = azurerm_storage_account.consumer["notifications"].primary_table_endpoint
      TABLE_NAME     = azurerm_storage_table.processed["notifications"].name
      ACS_ENDPOINT   = var.communication_service == null ? "" : var.communication_service.endpoint
      EMAIL_SENDER   = var.communication_service == null ? "" : var.communication_service.sender
    }
    analytics = {
      LAKE_ENDPOINT  = azurerm_storage_account.lake.primary_blob_endpoint
      LAKE_CONTAINER = azurerm_storage_container.events.name
    }
  }
}

resource "azurerm_function_app_flex_consumption" "consumer" {
  for_each = local.consumers

  name                = "${local.name}-${each.key}-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.consumer[each.key].id
  tags                = var.tags

  runtime_name           = "python"
  runtime_version        = "3.13"
  instance_memory_in_mb  = var.function_instance_memory_mb
  maximum_instance_count = var.consumer_max_instances

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.consumer[each.key].primary_blob_endpoint}${azurerm_storage_container.package[each.key].name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.consumer[each.key].id

  https_only                                     = true
  public_network_access_enabled                  = true # deployment endpoint (SCM, Entra ID only); the app itself denies all inbound below
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.consumer[each.key].id]
  }

  app_settings = merge(local.consumer_settings[each.key], {
    AZURE_CLIENT_ID   = azurerm_user_assigned_identity.consumer[each.key].client_id
    TOPIC_NAME        = azurerm_servicebus_topic.orders.name
    SUBSCRIPTION_NAME = azurerm_servicebus_subscription.consumer[each.key].name

    # Identity-based Service Bus connection used by the trigger (no connection string).
    ServiceBusConnection__fullyQualifiedNamespace = local.servicebus_fqdn
    ServiceBusConnection__credential              = "managedidentity"
    ServiceBusConnection__clientId                = azurerm_user_assigned_identity.consumer[each.key].client_id

    AzureWebJobsStorage__accountName = azurerm_storage_account.consumer[each.key].name
    AzureWebJobsStorage__credential  = "managedidentity"
    AzureWebJobsStorage__clientId    = azurerm_user_assigned_identity.consumer[each.key].client_id

    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "Authorization=AAD;ClientId=${azurerm_user_assigned_identity.consumer[each.key].client_id}"
  })

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"
    http2_enabled                          = true

    # Triggered by Service Bus only: no HTTP function, so nothing may call the app.
    ip_restriction_default_action     = "Deny"
    scm_use_main_ip_restriction       = false
    scm_ip_restriction_default_action = "Allow"
  }

  depends_on = [
    azurerm_role_assignment.consumer_host_storage,
    azurerm_role_assignment.consumer_receiver,
    azurerm_role_assignment.telemetry,
  ]

  # checkov:skip=CKV_AZURE_221:The public endpoint serves deployment (SCM, Entra ID only, basic auth off); the app denies all inbound (ip_restriction_default_action = Deny).
}

# --- analytics lake ----------------------------------------------------------------
# ADLS Gen2 container the analytics consumer lands raw events in, one blob per event ID under
# <type>/v<version>/dt=<date>/. Microsoft Fabric reads it through a OneLake shortcut without copying.
# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the resource group lock in prod and blob soft delete
resource "azurerm_storage_account" "lake" {
  name                     = "${substr(local.compact, 0, 13)}lake${local.suffix}"
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_tier             = "Standard"
  account_kind             = "StorageV2"
  account_replication_type = var.storage_replication_type
  is_hns_enabled           = true
  tags                     = var.tags

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  local_user_enabled                = false
  infrastructure_encryption_enabled = true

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
  # checkov:skip=CKV_AZURE_35:The analytics function (no VNet integration) and Fabric shortcuts reach it over the public endpoint; access is Entra ID only (shared keys disabled).
  # checkov:skip=CKV_AZURE_59:Same as above.
  # checkov:skip=CKV2_AZURE_33:Same as above: add private endpoints together with VNet integration of the function.
  # checkov:skip=CKV_AZURE_33:Queue service is not used.
  # checkov:skip=CKV_AZURE_206:Raw events can be replayed from PostgreSQL outbox retention or rebuilt; ZRS in prod via storage_replication_type.
}

# tflint-ignore: azurerm_resources_missing_prevent_destroy # protected by the resource group lock in prod
resource "azurerm_storage_container" "events" {
  name                  = "events"
  storage_account_id    = azurerm_storage_account.lake.id
  container_access_type = "private"

  # checkov:skip=CKV2_AZURE_21:Blob reads and writes are logged by the blob service diagnostic setting (monitoring.tf).
}
