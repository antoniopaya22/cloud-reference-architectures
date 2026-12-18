output "api_url" {
  description = "Base URL of the producer API (POST /jobs, GET /jobs/{id})."
  value       = "https://${azurerm_container_app.api.ingress[0].fqdn}"
}

output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "servicebus_namespace" {
  description = "Service Bus namespace (FQDN) holding the jobs queue."
  value       = "${azurerm_servicebus_namespace.this.name}.servicebus.windows.net"
}

output "queue_name" {
  description = "Queue the API and the scheduler send jobs to; its dead-letter subqueue is <queue>/$DeadLetterQueue."
  value       = azurerm_servicebus_queue.jobs.name
}

output "storage_account_name" {
  description = "Storage account with the results container and the job status table."
  value       = azurerm_storage_account.this.name
}

output "worker_job_name" {
  description = "Event-driven Container Apps job that processes the queue."
  value       = azurerm_container_app_job.worker.name
}

output "scheduler_job_name" {
  description = "Scheduled Container Apps job that enqueues the periodic job."
  value       = azurerm_container_app_job.scheduler.name
}
