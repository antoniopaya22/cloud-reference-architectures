output "url" {
  description = "Public URL of the application (SPA at /, API at /api/)."
  value       = "https://${azurerm_cdn_frontdoor_endpoint.this.host_name}"
}

output "resource_group_name" {
  description = "Resource group holding the whole stack."
  value       = azurerm_resource_group.this.name
}

output "spa_storage_account" {
  description = "Storage account to upload the SPA build to (container $web)."
  value       = azurerm_storage_account.spa.name
}

output "container_app_name" {
  description = "Container app running the API; CI updates its image."
  value       = azurerm_container_app.api.name
}

output "container_app_environment_id" {
  description = "Container Apps environment; approve the Front Door private endpoint connection on it."
  value       = azurerm_container_app_environment.this.id
}

output "storage_account_id" {
  description = "SPA storage account; approve the Front Door private endpoint connection on it."
  value       = azurerm_storage_account.spa.id
}

output "api_identity_client_id" {
  description = "Client ID of the API's managed identity (AZURE_CLIENT_ID)."
  value       = azurerm_user_assigned_identity.api.client_id
}

output "postgres_fqdn" {
  description = "Private FQDN of the PostgreSQL server."
  value       = azurerm_postgresql_flexible_server.this.fqdn
}

output "redis_hostname" {
  description = "Hostname of the Managed Redis instance (port 10000, TLS)."
  value       = azurerm_managed_redis.this.hostname
}

output "key_vault_uri" {
  description = "URI of the stack's Key Vault."
  value       = azurerm_key_vault.this.vault_uri
}
