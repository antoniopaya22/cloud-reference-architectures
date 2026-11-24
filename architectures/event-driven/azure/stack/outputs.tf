output "resource_group_name" {
  description = "Resource group holding the stack."
  value       = azurerm_resource_group.this.name
}

output "orders_url" {
  description = "Orders service URL (internal to the Container Apps environment unless orders_allowed_ip_ranges is set)."
  value       = "https://${azurerm_container_app.orders.ingress[0].fqdn}"
}

output "relay_job_name" {
  description = "Scheduled Container Apps job that publishes the outbox."
  value       = azurerm_container_app_job.relay.name
}

output "migrate_job_name" {
  description = "Manual Container Apps job that creates the tables and the database roles; start it after each deploy."
  value       = azurerm_container_app_job.migrate.name
}

output "servicebus_namespace" {
  description = "Service Bus namespace (Entra ID only)."
  value       = azurerm_servicebus_namespace.this.name
}

output "topic_name" {
  description = "Topic the relay publishes to."
  value       = azurerm_servicebus_topic.orders.name
}

output "consumer_function_apps" {
  description = "Function App of each consumer; publish src/<consumer> to it."
  value       = { for k, f in azurerm_function_app_flex_consumption.consumer : k => f.name }
}

output "dead_letter_queues" {
  description = "Queue each consumer's dead letters are forwarded to."
  value       = { for k, q in azurerm_servicebus_queue.dead_letters : k => q.name }
}

output "postgres_fqdn" {
  description = "Private FQDN of the PostgreSQL server."
  value       = azurerm_postgresql_flexible_server.this.fqdn
}

output "lake_account_name" {
  description = "ADLS Gen2 account with the raw events (container \"events\"); point a Fabric OneLake shortcut at it."
  value       = azurerm_storage_account.lake.name
}
