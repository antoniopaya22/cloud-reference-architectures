output "tenant_id" {
  description = "Entra ID tenant (AZURE_TENANT_ID in the workflows)."
  value       = data.azurerm_client_config.current.tenant_id
}

output "subscription_id" {
  description = "Subscription of the bootstrap resources (AZURE_SUBSCRIPTION_ID in the workflows)."
  value       = data.azurerm_client_config.current.subscription_id
}

output "plan_client_id" {
  description = "Client ID of the plan identity (AZURE_CLIENT_ID in plan.yml)."
  value       = azurerm_user_assigned_identity.plan.client_id
}

output "apply_client_id" {
  description = "Client ID of the apply identity (AZURE_CLIENT_ID in apply.yml)."
  value       = azurerm_user_assigned_identity.apply.client_id
}

output "state_resource_group_name" {
  description = "Resource group of the state account (backend resource_group_name)."
  value       = azurerm_resource_group.this.name
}

output "state_storage_account_name" {
  description = "State storage account (backend storage_account_name)."
  value       = azurerm_storage_account.state.name
}

output "bootstrap_container_name" {
  description = "Container holding this stack's own state (no CI access)."
  value       = azurerm_storage_container.bootstrap.name
}

output "state_container_name" {
  description = "State container (backend container_name)."
  value       = azurerm_storage_container.state.name
}
