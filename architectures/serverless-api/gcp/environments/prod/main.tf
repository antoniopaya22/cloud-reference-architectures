locals {
  environment = "prod"
}

module "stack" {
  source = "../../stack"

  project     = var.project
  environment = local.environment
  region      = var.region

  function_memory        = "1Gi"
  function_cpu           = "1"
  function_max_instances = 30
  function_concurrency   = 20
  deletion_protection    = true
}
