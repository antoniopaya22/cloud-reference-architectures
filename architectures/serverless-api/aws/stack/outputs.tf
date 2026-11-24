output "api_url" {
  description = "Base URL of the HTTP API."
  value       = aws_apigatewayv2_stage.default.invoke_url
}

output "table_name" {
  description = "DynamoDB table holding the items."
  value       = aws_dynamodb_table.items.name
}

output "function_name" {
  description = "Lambda function serving the API."
  value       = aws_lambda_function.api.function_name
}
