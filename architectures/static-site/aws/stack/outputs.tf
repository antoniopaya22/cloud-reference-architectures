output "url" {
  description = "Public URL of the site (the form API is under /api/)."
  value       = length(var.aliases) > 0 ? "https://${var.aliases[0]}" : "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "cloudfront_distribution_id" {
  description = "Distribution serving the site."
  value       = aws_cloudfront_distribution.site.id
}

output "cloudfront_domain_name" {
  description = "Point the aliases (Route 53 alias or CNAME) here."
  value       = aws_cloudfront_distribution.site.domain_name
}

output "site_bucket" {
  description = "Bucket CI publishes to (assets/, releases/<id>/, _errors/)."
  value       = aws_s3_bucket.site.bucket
}

output "assets_path" {
  description = "Path of the shared, content-hashed assets."
  value       = var.assets_path
}

output "key_value_store_arn" {
  description = "KeyValueStore holding the live release (key \"release\"); CI changes it to deploy or roll back."
  value       = aws_cloudfront_key_value_store.site.arn
}

output "form_function_name" {
  description = "Lambda function handling /api/*."
  value       = aws_lambda_function.form.function_name
}

output "submissions_bucket" {
  description = "Bucket where accepted form submissions are stored (submissions/<id>.json)."
  value       = aws_s3_bucket.submissions.bucket
}
