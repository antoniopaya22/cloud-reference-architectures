output "url" {
  value = module.stack.url
}

output "load_balancer_ip" {
  value = module.stack.load_balancer_ip
}

output "url_map" {
  value = module.stack.url_map
}

output "site_bucket" {
  value = module.stack.site_bucket
}

output "live_release" {
  value = module.stack.live_release
}

output "form_function" {
  value = module.stack.form_function
}

output "submissions_bucket" {
  value = module.stack.submissions_bucket
}
