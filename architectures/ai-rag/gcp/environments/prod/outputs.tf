output "orchestrator_url" {
  value = module.stack.orchestrator_url
}

output "orchestrator_service" {
  value = module.stack.orchestrator_service
}

output "ingest_job" {
  value = module.stack.ingest_job
}

output "docs_bucket" {
  value = module.stack.docs_bucket
}

output "image_repository" {
  value = module.stack.image_repository
}

output "db_connection_name" {
  value = module.stack.db_connection_name
}

output "db_users" {
  value = module.stack.db_users
}
