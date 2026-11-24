# Runs offline: `terraform test` in stack/ needs no Google Cloud project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = {
      project = "acme-web-000000"
      region  = "europe-west1"
    }
  }
}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.api.name == "acme-dev-api"
    error_message = "API service must be <project>-<env>-api"
  }
  assert {
    condition     = google_sql_database_instance.main.name == "acme-dev-pg"
    error_message = "database instance must be <project>-<env>-pg"
  }
  assert {
    condition     = google_memorystore_instance.cache.instance_id == "acme-dev-cache"
    error_message = "cache must be <project>-<env>-cache"
  }
}

run "api_is_reachable_only_through_the_load_balancer" {
  command = plan

  assert {
    condition     = google_cloud_run_v2_service.api.ingress == "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER"
    error_message = "Cloud Run ingress must be limited to the load balancer"
  }
  assert {
    condition     = google_cloud_run_v2_service.api.default_uri_disabled
    error_message = "the run.app URL must be disabled"
  }
  assert {
    condition     = google_cloud_run_v2_service.api.template[0].vpc_access[0].egress == "PRIVATE_RANGES_ONLY"
    error_message = "the API must use Direct VPC egress for private ranges"
  }
  assert {
    condition     = google_compute_backend_service.api.load_balancing_scheme == "EXTERNAL_MANAGED"
    error_message = "the API must sit behind the global external Application Load Balancer"
  }
}

run "database_is_private_and_uses_iam_auth" {
  command = plan

  assert {
    condition     = google_sql_database_instance.main.settings[0].ip_configuration[0].ipv4_enabled == false
    error_message = "Cloud SQL must not have a public IP"
  }
  assert {
    condition     = google_sql_database_instance.main.settings[0].ip_configuration[0].ssl_mode == "ENCRYPTED_ONLY"
    error_message = "Cloud SQL must refuse unencrypted connections"
  }
  assert {
    condition     = contains([for f in google_sql_database_instance.main.settings[0].database_flags : "${f.name}=${f.value}"], "cloudsql.iam_authentication=on")
    error_message = "IAM database authentication must be on"
  }
  assert {
    condition     = google_sql_user.api.type == "CLOUD_IAM_SERVICE_ACCOUNT"
    error_message = "the API must log in as its service account, not with a password"
  }
  assert {
    condition     = google_sql_database_instance.main.settings[0].backup_configuration[0].point_in_time_recovery_enabled
    error_message = "point-in-time recovery must be on"
  }
}

run "cache_is_private_encrypted_and_iam_authenticated" {
  command = plan

  assert {
    condition     = google_memorystore_instance.cache.transit_encryption_mode == "SERVER_AUTHENTICATION"
    error_message = "the cache must require TLS"
  }
  assert {
    condition     = google_memorystore_instance.cache.authorization_mode == "IAM_AUTH"
    error_message = "the cache must use IAM authentication"
  }
  assert {
    condition     = google_network_connectivity_service_connection_policy.memorystore.service_class == "gcp-memorystore"
    error_message = "a PSC service connection policy must exist for Memorystore"
  }
}

run "without_domain_serves_http_only" {
  command = plan

  assert {
    condition     = length(google_compute_global_forwarding_rule.https) == 0 && length(google_compute_managed_ssl_certificate.main) == 0
    error_message = "no certificate or HTTPS listener without a domain"
  }
}

run "with_domain_redirects_http_to_https" {
  command = plan

  variables {
    domain = "app.example.com"
  }

  assert {
    condition     = length(google_compute_global_forwarding_rule.https) == 1
    error_message = "an HTTPS listener must exist when a domain is set"
  }
  assert {
    condition     = google_compute_url_map.redirect[0].default_url_redirect[0].https_redirect
    error_message = "port 80 must redirect to HTTPS"
  }
  assert {
    condition     = google_compute_ssl_policy.main[0].min_tls_version == "TLS_1_2"
    error_message = "TLS 1.2 must be the minimum"
  }
}

run "cloud_armor_blocks_owasp_and_rate_limits" {
  command = plan

  assert {
    condition     = length([for r in google_compute_security_policy.api.rule : r if r.action == "deny(403)"]) == 10
    error_message = "the preconfigured WAF rules must block"
  }
  assert {
    condition     = length([for r in google_compute_security_policy.api.rule : r if r.action == "rate_based_ban"]) == 1
    error_message = "a per-IP rate limit must exist"
  }
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
