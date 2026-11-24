output "url" {
  description = "Public URL of the application (SPA at /, API at /api/)."
  value       = length(var.aliases) > 0 ? "https://${var.aliases[0]}" : "https://${aws_cloudfront_distribution.main.domain_name}"
}

output "cloudfront_distribution_id" {
  description = "Distribution to invalidate after uploading a new SPA build."
  value       = aws_cloudfront_distribution.main.id
}

output "spa_bucket" {
  description = "Bucket CI uploads the SPA build to."
  value       = aws_s3_bucket.spa.bucket
}

output "alb_dns_name" {
  description = "Point alb_origin_domain_name (CNAME/alias) here when you enable HTTPS to the origin."
  value       = aws_lb.api.dns_name
}

output "ecs_cluster" {
  description = "ECS cluster running the API."
  value       = aws_ecs_cluster.main.name
}

output "ecs_service" {
  description = "ECS service CI updates with new task definition revisions."
  value       = aws_ecs_service.api.name
}

output "task_definition_family" {
  description = "Task definition family CI registers new revisions in."
  value       = aws_ecs_task_definition.api.family
}

output "db_endpoint" {
  description = "Writer endpoint of the Aurora cluster."
  value       = aws_rds_cluster.main.endpoint
}

output "db_master_secret_arn" {
  description = "Secrets Manager secret (managed by RDS) with the master credentials, for migrations and break-glass."
  value       = aws_rds_cluster.main.master_user_secret[0].secret_arn
}

output "cache_endpoint" {
  description = "TLS endpoint of the Valkey cache."
  value       = "${aws_elasticache_serverless_cache.main.endpoint[0].address}:${aws_elasticache_serverless_cache.main.endpoint[0].port}"
}

output "app_secret_arn" {
  description = "Secrets Manager secret injected into the API as SESSION_SECRET."
  value       = aws_secretsmanager_secret.app.arn
}
