output "api_url" {
  value = module.stack.api_url
}

output "docs_bucket" {
  value = module.stack.docs_bucket
}

output "repository_urls" {
  value = module.stack.repository_urls
}

output "db_cluster_arn" {
  value = module.stack.db_cluster_arn
}

output "db_master_secret_arn" {
  value = module.stack.db_master_secret_arn
}

output "guardrail" {
  value = module.stack.guardrail
}
