output "api_url" {
  description = "Base URL of the items API on API Management (send Ocp-Apim-Subscription-Key)."
  value       = "${azurerm_api_management.this.gateway_url}/${azurerm_api_management_api.items.path}"
}

output "api_management_id" {
  description = "API Management instance; subscriptions to the items product are created against it."
  value       = azurerm_api_management.this.id
}

output "product_id" {
  description = "API Management product clients subscribe to."
  value       = azurerm_api_management_product.items.product_id
}

output "function_app_name" {
  description = "Function app serving the API; deploy src/ to it."
  value       = azurerm_function_app_flex_consumption.api.name
}

output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "cosmos_account_name" {
  description = "Cosmos DB account holding the items."
  value       = azurerm_cosmosdb_account.this.name
}
