output "orders_function_name" {
  value = module.stack.orders_function_name
}

output "relay_function_name" {
  value = module.stack.relay_function_name
}

output "event_bus_name" {
  value = module.stack.event_bus_name
}

output "dlq_urls" {
  value = module.stack.dlq_urls
}

output "consumer_table_names" {
  value = module.stack.consumer_table_names
}

output "athena_workgroup" {
  value = module.stack.athena_workgroup
}

output "glue_database" {
  value = module.stack.glue_database
}

# Read by db/bootstrap.py (terraform output -json | python3 ../../db/bootstrap.py).
output "db_cluster_arn" {
  value = module.stack.db_cluster_arn
}

output "db_name" {
  value = module.stack.db_name
}

output "db_master_secret_arn" {
  value = module.stack.db_master_secret_arn
}

output "db_role_secret_arns" {
  value = module.stack.db_role_secret_arns
}
