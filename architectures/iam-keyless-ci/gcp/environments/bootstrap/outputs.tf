output "state_bucket" {
  value = module.stack.state_bucket
}

output "workload_identity_provider" {
  value = module.stack.workload_identity_provider
}

output "plan_service_account" {
  value = module.stack.plan_service_account
}

output "apply_service_account" {
  value = module.stack.apply_service_account
}
