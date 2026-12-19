output "webhook_base_url" {
  description = "Providers send to <webhook_base_url>/<provider>."
  value       = "https://${azurerm_function_app_flex_consumption.app["receiver"].default_hostname}/webhooks"
}

output "function_apps" {
  description = "Function App of the receiver and of the processor; publish src/receiver and src/processor to them."
  value       = { for k, f in azurerm_function_app_flex_consumption.app : k => f.name }
}

output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "key_vault_name" {
  description = "Key Vault with the signing secrets and the stack key."
  value       = azurerm_key_vault.stack.name
}

output "signing_secret_names" {
  description = "Key Vault secret holding each provider's signing secret(s)."
  value       = local.secret_names
}

output "cosmos_account_name" {
  description = "Cosmos DB account with the webhooks database and the inbox container."
  value       = azurerm_cosmosdb_account.this.name
}

output "servicebus_namespace" {
  description = "Service Bus namespace (FQDN) with the webhooks queue."
  value       = local.servicebus
}

output "queue_name" {
  description = "Queue between receiver and processor; its dead letters are at <queue_name>/$DeadLetterQueue."
  value       = azurerm_servicebus_queue.webhooks.name
}
