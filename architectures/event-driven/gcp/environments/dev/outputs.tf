output "orders_url" {
  value = module.stack.orders_url
}

output "topic" {
  value = module.stack.topic
}

output "subscriptions" {
  value = module.stack.subscriptions
}

output "dead_letter_subscriptions" {
  value = module.stack.dead_letter_subscriptions
}

output "relay_job" {
  value = module.stack.relay_job
}

output "db_instance_connection_name" {
  value = module.stack.db_instance_connection_name
}

output "db_iam_users" {
  value = module.stack.db_iam_users
}

output "analytics_table" {
  value = module.stack.analytics_table
}

output "email_secret" {
  value = module.stack.email_secret
}
