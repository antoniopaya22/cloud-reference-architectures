output "state_bucket" {
  description = "Bucket for every stack's state: pass it as -backend-config=bucket=<value>."
  value       = aws_s3_bucket.state.bucket
}

output "state_kms_key_arn" {
  description = "Key that encrypts the state bucket."
  value       = aws_kms_key.state.arn
}

output "plan_role_arn" {
  description = "Role for terraform plan on pull requests (role-to-assume in plan.yml)."
  value       = aws_iam_role.plan.arn
}

output "apply_role_arn" {
  description = "Role for terraform apply on the protected branch (role-to-assume in apply.yml)."
  value       = aws_iam_role.apply.arn
}

output "apply_permissions_boundary_arn" {
  description = "Boundary that application stacks must set on every IAM role they create (permissions_boundary)."
  value       = aws_iam_policy.apply_boundary.arn
}

output "oidc_provider_arn" {
  description = "GitHub Actions OIDC provider trusted by both roles."
  value       = local.oidc_provider
}
