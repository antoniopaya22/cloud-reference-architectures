output "tenant_id" {
  value = module.stack.tenant_id
}

output "subscription_id" {
  value = module.stack.subscription_id
}

output "plan_client_id" {
  value = module.stack.plan_client_id
}

output "apply_client_id" {
  value = module.stack.apply_client_id
}

output "state_resource_group_name" {
  value = module.stack.state_resource_group_name
}

output "state_storage_account_name" {
  value = module.stack.state_storage_account_name
}

output "state_container_name" {
  value = module.stack.state_container_name
}
