output "api_url" {
  description = "Base URL of the API: POST /uploads, GET /uploads/{file_id}."
  value       = "https://${azurerm_function_app_flex_consumption.api.default_hostname}"
}

output "api_function_app_name" {
  description = "Function app serving the API; publish src/api to it."
  value       = azurerm_function_app_flex_consumption.api.name
}

output "processor_function_app_name" {
  description = "Function app processing scan results; publish src/processor to it."
  value       = azurerm_function_app_flex_consumption.processor.name
}

output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "uploads_account_name" {
  description = "Storage account browsers upload to (incoming container, scanned by Defender)."
  value       = azurerm_storage_account.uploads.name
}

output "files_account_name" {
  description = "Storage account with the clean and quarantine containers and the results table."
  value       = azurerm_storage_account.files.name
}

output "document_intelligence_endpoint" {
  description = "Document Intelligence endpoint the processor calls."
  value       = azurerm_cognitive_account.docintel.endpoint
}
