locals {
  environment = "dev"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  function_memory        = "512Mi"
  function_cpu           = "1"
  function_max_instances = 3
  function_concurrency   = 10
  deletion_protection    = false
}
