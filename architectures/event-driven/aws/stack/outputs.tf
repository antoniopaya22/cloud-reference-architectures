output "orders_function_name" {
  description = "The orders service: invoke it to create an order (see README)."
  value       = aws_lambda_function.fn["orders"].function_name
}

output "relay_function_name" {
  description = "The outbox relay; invoke it by hand to publish right away instead of waiting for the schedule."
  value       = aws_lambda_function.fn["relay"].function_name
}

output "event_bus_name" {
  description = "Custom EventBridge bus the relay publishes to."
  value       = aws_cloudwatch_event_bus.main.name
}

output "event_source" {
  description = "EventBridge source of the published events."
  value       = local.event_source
}

output "schema_registry_name" {
  description = "Schema registry holding the event contracts."
  value       = aws_schemas_registry.events.name
}

output "consumer_queue_urls" {
  description = "Queue of each Lambda consumer."
  value       = { for c in local.consumers : c => aws_sqs_queue.consumer[c].url }
}

output "dlq_urls" {
  description = "Dead-letter queue of each consumer, analytics included."
  value       = merge({ for c in local.consumers : c => aws_sqs_queue.dlq[c].url }, { analytics = aws_sqs_queue.analytics_dlq.url })
}

output "consumer_table_names" {
  description = "Idempotency table of each Lambda consumer (billing: the charges ledger)."
  value       = { for c in local.consumers : c => aws_dynamodb_table.consumer[c].name }
}

output "analytics_bucket" {
  description = "S3 bucket with the events as Parquet, partitioned by day."
  value       = aws_s3_bucket.analytics.bucket
}

output "athena_workgroup" {
  description = "Athena workgroup to query <glue_database>.events."
  value       = aws_athena_workgroup.analytics.name
}

output "glue_database" {
  description = "Glue database with the events table."
  value       = aws_glue_catalog_database.events.name
}

output "db_cluster_arn" {
  description = "Aurora cluster, for the RDS Data API."
  value       = aws_rds_cluster.main.arn
}

output "db_master_secret_arn" {
  description = "Secrets Manager secret (managed by RDS) with the master credentials, for db/bootstrap.py and break-glass."
  value       = aws_rds_cluster.main.master_user_secret[0].secret_arn
}

output "db_role_secret_arns" {
  description = "Secret of each component's database login (orders, relay)."
  value       = { for r in local.db_roles : r => aws_secretsmanager_secret.db_role[r].arn }
}

output "alarm_topic_arn" {
  description = "SNS topic every alarm notifies."
  value       = aws_sns_topic.alarms.arn
}

output "db_name" {
  description = "Database holding the orders and outbox tables."
  value       = aws_rds_cluster.main.database_name
}
