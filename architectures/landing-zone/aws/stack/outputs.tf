output "organization_id" {
  description = "Organization ID (o-…)."
  value       = aws_organizations_organization.this.id
}

output "root_id" {
  description = "ID of the organization root (r-…)."
  value       = local.root_id
}

output "organizational_unit_ids" {
  description = "OU IDs by key: security, infrastructure, workloads, prod, nonprod, sandbox, suspended."
  value       = local.ou_ids
}

output "account_ids" {
  description = "Member account IDs by key. Copy the log-archive and security IDs into the root's variables."
  value       = { for k, a in aws_organizations_account.member : k => a.id }
}

output "cloudtrail_arn" {
  description = "Organization trail."
  value       = aws_cloudtrail.org.arn
}

output "log_bucket" {
  description = "Bucket in the log-archive account that holds the organization trail."
  value       = aws_s3_bucket.logs.id
}

output "permission_set_arns" {
  description = "Identity Center permission sets by name."
  value       = { for k, ps in aws_ssoadmin_permission_set.this : k => ps.arn }
}
