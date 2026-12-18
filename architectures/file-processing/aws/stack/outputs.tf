output "api_url" {
  description = "Base URL of the upload API (POST /uploads, GET /uploads/{id})."
  value       = aws_apigatewayv2_stage.default.invoke_url
}

output "bucket_name" {
  description = "Bucket receiving the uploads under incoming/."
  value       = aws_s3_bucket.uploads.id
}

output "table_name" {
  description = "DynamoDB table with the status and extracted text of every file."
  value       = aws_dynamodb_table.files.name
}

output "processor_function_name" {
  description = "Lambda function that acts on scan verdicts and Textract completions."
  value       = aws_lambda_function.processor.function_name
}

output "dead_letter_queue_url" {
  description = "Messages the processor gave up on; redrive them after fixing the cause."
  value       = aws_sqs_queue.processor_dlq.url
}

output "alerts_topic_arn" {
  description = "SNS topic receiving alarms and malware alerts."
  value       = aws_sns_topic.alerts.arn
}
