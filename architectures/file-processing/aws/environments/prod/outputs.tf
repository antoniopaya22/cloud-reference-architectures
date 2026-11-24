output "api_url" {
  value = module.stack.api_url
}

output "bucket_name" {
  value = module.stack.bucket_name
}

output "table_name" {
  value = module.stack.table_name
}

output "dead_letter_queue_url" {
  value = module.stack.dead_letter_queue_url
}

output "alerts_topic_arn" {
  value = module.stack.alerts_topic_arn
}
