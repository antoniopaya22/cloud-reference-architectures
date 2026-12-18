output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "orchestrator_url" {
  description = "HTTPS URL of the orchestrator (POST /ask with an Entra ID token)."
  value       = "https://${azurerm_container_app.orchestrator.ingress[0].fqdn}"
}

output "orchestrator_app_name" {
  description = "Container app running the orchestrator; CI updates its image."
  value       = azurerm_container_app.orchestrator.name
}

output "ingest_job_name" {
  description = "Container Apps job that ingests queued documents."
  value       = azurerm_container_app_job.ingest.name
}

output "index_setup_job_name" {
  description = "Manual job that creates the search index; run it once after the first deploy."
  value       = azurerm_container_app_job.index_setup.name
}

output "documents_url" {
  description = "Blob container for source documents (set the allowed_groups metadata on each blob)."
  value       = "${azurerm_storage_account.docs.primary_blob_endpoint}${azurerm_storage_container.docs.name}"
}

output "api_scope" {
  description = "OAuth scope clients request to call the orchestrator."
  value       = "${azuread_application_identifier_uri.rag.identifier_uri}/ask"
}

output "api_client_id" {
  description = "Client ID of the Entra ID application; assign users or groups to its enterprise application."
  value       = azuread_application.rag.client_id
}

output "ai_endpoint" {
  description = "Foundry endpoint (private)."
  value       = local.common_env.AI_ENDPOINT
}

output "search_endpoint" {
  description = "AI Search endpoint (private)."
  value       = local.common_env.SEARCH_ENDPOINT
}
