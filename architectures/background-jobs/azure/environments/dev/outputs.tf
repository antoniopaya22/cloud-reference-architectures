output "api_url" {
  value = module.stack.api_url
}

output "resource_group_name" {
  value = module.stack.resource_group_name
}

output "servicebus_namespace" {
  value = module.stack.servicebus_namespace
}

output "storage_account_name" {
  value = module.stack.storage_account_name
}

output "worker_job_name" {
  value = module.stack.worker_job_name
}

output "scheduler_job_name" {
  value = module.stack.scheduler_job_name
}
