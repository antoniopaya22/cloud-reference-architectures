output "api_url" {
  value = module.stack.api_url
}

output "incoming_bucket" {
  value = module.stack.incoming_bucket
}

output "cvd_mirror_bucket" {
  value = module.stack.cvd_mirror_bucket
}

output "image_repository" {
  value = module.stack.image_repository
}

output "firestore_database" {
  value = module.stack.firestore_database
}

output "scan_trigger_subscription" {
  value = module.stack.scan_trigger_subscription
}
