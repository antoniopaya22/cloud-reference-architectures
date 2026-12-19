output "url" {
  description = "Public URL of the site (the form API is under /api/)."
  value       = var.custom_domain == "" ? "https://${azurerm_cdn_frontdoor_endpoint.this.host_name}" : "https://${var.custom_domain}"
}

output "endpoint_host_name" {
  description = "Front Door endpoint host name; point the custom domain's CNAME here."
  value       = azurerm_cdn_frontdoor_endpoint.this.host_name
}

output "custom_domain_validation_token" {
  description = "Value of the TXT record _dnsauth.<custom_domain> when the zone is not in Azure DNS."
  value       = one(azurerm_cdn_frontdoor_custom_domain.this[*].validation_token)
}

output "resource_group_name" {
  description = "Resource group holding the whole stack."
  value       = azurerm_resource_group.this.name
}

output "site_storage_account" {
  description = "Storage account CI publishes to (container $web: assets/, releases/<id>/, _errors/)."
  value       = azurerm_storage_account.site.name
}

output "storage_account_id" {
  description = "Site storage account; approve the Front Door private endpoint connection on it."
  value       = azurerm_storage_account.site.id
}

output "live_release" {
  description = "Release Front Door serves."
  value       = var.live_release
}

output "function_app_name" {
  description = "Function app handling /api/*; publish src/ to it."
  value       = azurerm_function_app_flex_consumption.form.name
}

output "submissions_container" {
  description = "Storage account and container holding accepted submissions."
  value       = "${azurerm_storage_account.function.name}/${azurerm_storage_container.submissions.name}"
}
