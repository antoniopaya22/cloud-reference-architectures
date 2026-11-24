output "api_url" {
  value = module.stack.api_url
}

output "jobs_topic" {
  value = module.stack.jobs_topic
}

output "dead_letter_subscription" {
  value = module.stack.dead_letter_subscription
}

output "results_bucket" {
  value = module.stack.results_bucket
}

output "firestore_database" {
  value = module.stack.firestore_database
}
