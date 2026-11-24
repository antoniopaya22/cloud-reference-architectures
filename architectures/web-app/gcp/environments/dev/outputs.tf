output "url" {
  value = module.stack.url
}

output "load_balancer_ip" {
  value = module.stack.load_balancer_ip
}

output "spa_bucket" {
  value = module.stack.spa_bucket
}

output "api_service" {
  value = module.stack.api_service
}

output "api_service_account" {
  value = module.stack.api_service_account
}

output "db_instance_connection_name" {
  value = module.stack.db_instance_connection_name
}
