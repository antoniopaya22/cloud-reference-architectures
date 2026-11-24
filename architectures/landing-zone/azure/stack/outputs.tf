output "management_group_ids" {
  description = "Management group IDs by key: root, platform, management, connectivity, identity, landingzones, corp, online, sandbox, decommissioned."
  value       = local.management_group_ids
}

output "subscription_ids" {
  description = "Subscription IDs by key, existing and created."
  value       = local.subscription_ids
}

output "log_analytics_workspace_id" {
  description = "Resource ID of the central Log Analytics workspace."
  value       = azurerm_log_analytics_workspace.central.id
}

output "policy_assignment_ids" {
  description = "Policy assignment IDs by name."
  value       = { for k, a in azurerm_management_group_policy_assignment.this : k => a.id }
}
