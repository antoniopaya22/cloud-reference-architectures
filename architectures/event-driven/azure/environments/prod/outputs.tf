output "resource_group_name" {
  value = module.stack.resource_group_name
}

output "orders_url" {
  value = module.stack.orders_url
}

output "relay_job_name" {
  value = module.stack.relay_job_name
}

output "migrate_job_name" {
  value = module.stack.migrate_job_name
}

output "servicebus_namespace" {
  value = module.stack.servicebus_namespace
}

output "consumer_function_apps" {
  value = module.stack.consumer_function_apps
}

output "dead_letter_queues" {
  value = module.stack.dead_letter_queues
}

output "lake_account_name" {
  value = module.stack.lake_account_name
}
