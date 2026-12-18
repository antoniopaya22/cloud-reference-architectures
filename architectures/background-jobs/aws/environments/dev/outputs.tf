output "producer_url" {
  value = module.stack.producer_url
}

output "queue_url" {
  value = module.stack.queue_url
}

output "dlq_url" {
  value = module.stack.dlq_url
}

output "table_name" {
  value = module.stack.table_name
}

output "results_bucket" {
  value = module.stack.results_bucket
}
