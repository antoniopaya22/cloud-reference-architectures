output "url" {
  value = module.stack.url
}

output "spa_bucket" {
  value = module.stack.spa_bucket
}

output "cloudfront_distribution_id" {
  value = module.stack.cloudfront_distribution_id
}

output "alb_dns_name" {
  value = module.stack.alb_dns_name
}

output "ecs_cluster" {
  value = module.stack.ecs_cluster
}

output "ecs_service" {
  value = module.stack.ecs_service
}

output "task_definition_family" {
  value = module.stack.task_definition_family
}

output "db_endpoint" {
  value = module.stack.db_endpoint
}

output "db_master_secret_arn" {
  value = module.stack.db_master_secret_arn
}

output "cache_endpoint" {
  value = module.stack.cache_endpoint
}
