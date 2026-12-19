output "url" {
  value = module.stack.url
}

output "cloudfront_distribution_id" {
  value = module.stack.cloudfront_distribution_id
}

output "cloudfront_domain_name" {
  value = module.stack.cloudfront_domain_name
}

output "site_bucket" {
  value = module.stack.site_bucket
}

output "assets_path" {
  value = module.stack.assets_path
}

output "key_value_store_arn" {
  value = module.stack.key_value_store_arn
}

output "form_function_name" {
  value = module.stack.form_function_name
}

output "submissions_bucket" {
  value = module.stack.submissions_bucket
}
