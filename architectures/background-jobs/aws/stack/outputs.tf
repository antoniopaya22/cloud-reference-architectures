output "producer_url" {
  description = "IAM-authenticated function URL of the producer (POST /jobs, GET /jobs/{id}); sign requests with SigV4."
  value       = aws_lambda_function_url.producer.function_url
}

output "queue_url" {
  description = "Jobs queue."
  value       = aws_sqs_queue.jobs.url
}

output "dlq_url" {
  description = "Dead-letter queue; redrive from it once the cause is fixed."
  value       = aws_sqs_queue.dlq.url
}

output "table_name" {
  description = "DynamoDB table holding the job status."
  value       = aws_dynamodb_table.jobs.name
}

output "results_bucket" {
  description = "S3 bucket holding job results (results/<job_id>.json)."
  value       = aws_s3_bucket.results.bucket
}

output "alarm_topic_arn" {
  description = "SNS topic the alarms publish to; subscribe your on-call tooling."
  value       = aws_sns_topic.alarms.arn
}
