output "webhook_url" {
  value = module.stack.webhook_url
}

output "receiver_service" {
  value = module.stack.receiver_service
}

output "receiver_service_account" {
  value = module.stack.receiver_service_account
}

output "processor_function" {
  value = module.stack.processor_function
}

output "signing_secrets" {
  value = module.stack.signing_secrets
}

output "inbox_database" {
  value = module.stack.inbox_database
}

output "topic" {
  value = module.stack.topic
}

output "subscription" {
  value = module.stack.subscription
}

output "dead_letter_subscription" {
  value = module.stack.dead_letter_subscription
}
