output "state_bucket" {
  value = module.stack.state_bucket
}

output "plan_role_arn" {
  value = module.stack.plan_role_arn
}

output "apply_role_arn" {
  value = module.stack.apply_role_arn
}

output "apply_permissions_boundary_arn" {
  value = module.stack.apply_permissions_boundary_arn
}
