output "webhook_base_url" {
  value = module.stack.webhook_base_url
}

output "function_apps" {
  value = module.stack.function_apps
}

output "resource_group_name" {
  value = module.stack.resource_group_name
}

output "key_vault_name" {
  value = module.stack.key_vault_name
}

output "signing_secret_names" {
  value = module.stack.signing_secret_names
}

output "servicebus_namespace" {
  value = module.stack.servicebus_namespace
}

output "queue_name" {
  value = module.stack.queue_name
}
