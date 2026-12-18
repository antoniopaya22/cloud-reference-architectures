output "api_url" {
  description = "Base URL of the HTTP API; POST /ask with a bearer token from your identity provider."
  value       = aws_apigatewayv2_stage.default.invoke_url
}

output "docs_bucket" {
  description = "Bucket for source documents. Set x-amz-meta-allowed-groups on every object."
  value       = aws_s3_bucket.docs.bucket
}

output "repository_urls" {
  description = "ECR repositories for the orchestrator and ingestion images."
  value       = { for k, r in aws_ecr_repository.app : k => r.repository_url }
}

output "db_cluster_arn" {
  description = "Aurora cluster ARN, for the schema bootstrap through the Data API."
  value       = aws_rds_cluster.main.arn
}

output "db_master_secret_arn" {
  description = "ARN of the RDS-managed master secret (the value stays in Secrets Manager), for the schema bootstrap only."
  value       = aws_rds_cluster.main.master_user_secret[0].secret_arn
}

output "guardrail" {
  description = "Guardrail id and the version the orchestrator uses."
  value       = { id = aws_bedrock_guardrail.main.guardrail_id, version = aws_bedrock_guardrail_version.main.version }
}

output "ingest_dead_letter_queue" {
  description = "Queue with S3 events that ingestion could not process."
  value       = aws_sqs_queue.ingest_dlq.url
}
