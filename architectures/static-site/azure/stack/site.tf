# The site's files: a storage account static website, reachable only by Front Door through Private Link
# (target "web"). The firewall denies everything else except the deployer's IP ranges, which CI needs to
# upload a release. Layout written by CI (README):
#   $web/assets/…          hashed files, shared by every release, never deleted by a deploy
#   $web/releases/<id>/…   HTML and every other file of one build; never modified after upload
#   $web/_errors/404.html  the not-found page
# tflint-ignore: azurerm_resources_missing_prevent_destroy # holds rebuildable releases; prod has the resource group delete lock.
resource "azurerm_storage_account" "site" {
  name                     = local.site_storage_name
  location                 = azurerm_resource_group.this.location
  resource_group_name      = azurerm_resource_group.this.name
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = var.site_replication_type

  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false # Entra ID only (the provider uses storage_use_azuread)
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  cross_tenant_replication_enabled  = false
  infrastructure_encryption_enabled = true
  local_user_enabled                = false

  public_network_access = "Enabled" # data plane still denied by default, see network_rules
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
    ip_rules       = var.deployer_ip_ranges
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
    expiration_period = "00.01:00:00"
  }

  tags = var.tags

  # checkov:skip=CKV_AZURE_59:default_action is Deny; public access stays on only so deployer_ip_ranges can upload releases.
  # checkov:skip=CKV_AZURE_206:Holds rebuildable releases; prod uses ZRS (site_replication_type), geo-replication adds cost for nothing.
  # checkov:skip=CKV2_AZURE_1:Public web content; Microsoft-managed keys plus infrastructure encryption are enough.
  # checkov:skip=CKV_AZURE_33:No queues are used in this account.
  # checkov:skip=CKV_AZURE_43:Name is derived in locals as 3-24 lowercase letters/digits; checkov cannot evaluate it (asserted in tests).
  # checkov:skip=CKV2_AZURE_33:Front Door creates and owns the private endpoint (origin private_link, target "web"), so it is not a resource here.
}

resource "azurerm_storage_account_static_website" "site" {
  storage_account_id = azurerm_storage_account.site.id
  index_document     = "index.html" # also answers /releases/<id>/blog/ with blog/index.html
  error_404_document = "_errors/404.html"

  depends_on = [azurerm_role_assignment.deployer]
}
