output "webhook_urls" {
  description = "URL each provider must be configured to call."
  value       = { for p in var.webhook_providers : p => "${trimsuffix(aws_apigatewayv2_stage.default.invoke_url, "/")}/webhooks/${p}" }
}

output "signing_secret_arns" {
  description = "Signing secret of each provider: put the provider-issued secret here (see README)."
  value       = { for p in var.webhook_providers : p => aws_secretsmanager_secret.signing[p].arn }
}

output "inbox_table_name" {
  description = "DynamoDB table holding every accepted raw event."
  value       = aws_dynamodb_table.inbox.name
}

output "queue_url" {
  description = "Queue between the receiver and the processor."
  value       = aws_sqs_queue.events.url
}

output "queue_arn" {
  description = "Queue ARN, the destination of a DLQ redrive."
  value       = aws_sqs_queue.events.arn
}

output "dlq_url" {
  description = "Dead-letter queue of the processor."
  value       = aws_sqs_queue.dlq.url
}

output "dlq_arn" {
  description = "Dead-letter queue ARN, the source of a redrive."
  value       = aws_sqs_queue.dlq.arn
}

output "receiver_function_name" {
  description = "Lambda function behind the webhook routes."
  value       = aws_lambda_function.fn["receiver"].function_name
}

output "processor_function_name" {
  description = "Lambda function that applies each event."
  value       = aws_lambda_function.fn["processor"].function_name
}

output "alarm_topic_arn" {
  description = "SNS topic every alarm notifies."
  value       = aws_sns_topic.alarms.arn
}
