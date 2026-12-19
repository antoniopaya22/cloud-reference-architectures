output "webhook_urls" {
  value = module.stack.webhook_urls
}

output "signing_secret_arns" {
  value = module.stack.signing_secret_arns
}

output "inbox_table_name" {
  value = module.stack.inbox_table_name
}

output "queue_arn" {
  value = module.stack.queue_arn
}

output "dlq_url" {
  value = module.stack.dlq_url
}

output "dlq_arn" {
  value = module.stack.dlq_arn
}

output "processor_function_name" {
  value = module.stack.processor_function_name
}
