output "organization_id" {
  value = module.stack.organization_id
}

output "account_ids" {
  value = module.stack.account_ids
}

output "organizational_unit_ids" {
  value = module.stack.organizational_unit_ids
}

output "cloudtrail_arn" {
  value = module.stack.cloudtrail_arn
}

output "log_bucket" {
  value = module.stack.log_bucket
}
