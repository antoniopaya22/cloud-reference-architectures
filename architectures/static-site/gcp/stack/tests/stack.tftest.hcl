# Runs offline: `terraform test` in stack/ needs no Google Cloud project.
mock_provider "google" {
  mock_data "google_client_config" {
    defaults = {
      project = "acme-site-000000"
      region  = "europe-west1"
    }
  }
  mock_data "google_project" {
    defaults = { number = "000000000000" }
  }
}

mock_provider "archive" {}

mock_provider "random" {}

variables {
  project     = "acme"
  environment = "dev"
}

run "names_follow_convention" {
  command = plan

  assert {
    condition     = google_cloudfunctions2_function.form.name == "acme-dev-form"
    error_message = "form function must be <project>-<env>-form"
  }
  assert {
    condition     = startswith(google_storage_bucket.site.name, "acme-dev-site-") && startswith(google_storage_bucket.submissions.name, "acme-dev-submissions-")
    error_message = "buckets must be <project>-<env>-<piece>-<suffix>"
  }
  assert {
    condition     = google_compute_url_map.main.name == "acme-dev-lb"
    error_message = "URL map must be <project>-<env>-lb"
  }
}

run "long_names_still_fit" {
  command = plan

  variables {
    project     = "acme-payments-platfrm"
    environment = "production"
  }

  assert {
    condition = alltrue([
      for id in [google_service_account.form.account_id, google_service_account.build.account_id] :
      can(regex("^[a-z][-a-z0-9]{4,28}[a-z0-9]$", id))
    ])
    error_message = "service account ids must be 6-30 characters"
  }
  assert {
    condition     = alltrue([for b in [google_storage_bucket.site.name, google_storage_bucket.submissions.name, google_storage_bucket.source.name] : length(b) <= 63])
    error_message = "bucket names must stay within 63 characters"
  }
}

run "origin_is_private" {
  command = plan

  assert {
    condition     = google_storage_bucket.site.public_access_prevention == "enforced" && google_storage_bucket.site.uniform_bucket_level_access
    error_message = "the site bucket must never be public"
  }
  assert {
    condition     = google_storage_bucket_iam_member.site_lb_read.member == "serviceAccount:service-000000000000@https-lb.iam.gserviceaccount.com" && google_storage_bucket_iam_member.site_lb_read.role == "roles/storage.objectViewer"
    error_message = "only the load balancer's service agent may read the site bucket"
  }
  assert {
    condition     = google_compute_backend_bucket.pages.cdn_policy[0].cache_mode == "FORCE_CACHE_ALL" && google_compute_backend_bucket.assets.cdn_policy[0].cache_mode == "FORCE_CACHE_ALL"
    error_message = "private objects are only cached with FORCE_CACHE_ALL"
  }
  assert {
    condition     = google_cloudfunctions2_function.form.service_config[0].ingress_settings == "ALLOW_INTERNAL_AND_GCLB"
    error_message = "the form must only be reachable through the load balancer"
  }
}

run "edge_serves_the_live_release" {
  command = plan

  variables {
    live_release = "a1b2c3d"
  }

  assert {
    condition     = one([for r in google_compute_url_map.main.path_matcher[0].route_rules : r.route_action[0].url_rewrite[0].path_prefix_rewrite if r.priority == 10]) == "/releases/a1b2c3d/"
    error_message = "pages must be rewritten into the live release"
  }
  assert {
    condition     = one([for r in google_compute_url_map.main.path_matcher[0].route_rules : r.match_rules[0].prefix_match if r.priority == 2]) == "/assets/"
    error_message = "hashed assets must be routed outside the releases"
  }
  assert {
    condition     = one([for r in google_compute_url_map.main.path_matcher[0].route_rules : r.match_rules[0].prefix_match if r.priority == 1]) == "/api/"
    error_message = "the form must be on /api/ of the same host"
  }
  assert {
    condition     = google_storage_bucket.site.website[0].main_page_suffix == "index.html" && google_storage_bucket.site.website[0].not_found_page == "_errors/404.html"
    error_message = "directories must serve index.html and missing pages the 404 page"
  }
}

run "assets_cached_long_html_revalidated" {
  command = plan

  assert {
    condition     = google_compute_backend_bucket.assets.cdn_policy[0].default_ttl == 31536000 && google_compute_backend_bucket.assets.cdn_policy[0].client_ttl == 31536000
    error_message = "hashed assets must be cached for a year at the edge and in the browser"
  }
  assert {
    condition     = google_compute_backend_bucket.pages.cdn_policy[0].default_ttl == 300 && google_compute_backend_bucket.pages.cdn_policy[0].client_ttl == 0
    error_message = "pages must stay briefly at the edge and be revalidated by browsers"
  }
}

run "http_only_without_domain" {
  command = plan

  assert {
    condition     = length(google_compute_managed_ssl_certificate.main) == 0 && length(google_compute_global_forwarding_rule.https) == 0
    error_message = "without a domain there is no certificate and no HTTPS listener"
  }
}

run "https_with_tls12_and_security_headers" {
  command = plan

  variables {
    domain = "www.example.com"
  }

  assert {
    condition     = google_compute_ssl_policy.main[0].min_tls_version == "TLS_1_2" && google_compute_ssl_policy.main[0].profile == "RESTRICTED"
    error_message = "HTTPS must require TLS 1.2 with the restricted profile"
  }
  assert {
    condition     = google_compute_url_map.redirect[0].default_url_redirect[0].https_redirect
    error_message = "port 80 must redirect to HTTPS"
  }
  assert {
    condition     = contains(google_compute_backend_bucket.pages.custom_response_headers, "Strict-Transport-Security: max-age=63072000; includeSubDomains; preload")
    error_message = "pages must carry HSTS"
  }
  assert {
    condition     = google_cloudfunctions2_function.form.service_config[0].environment_variables.ALLOWED_ORIGINS == "https://www.example.com"
    error_message = "the form must only accept posts from the site's domain"
  }
}

run "secrets_only_at_runtime" {
  command = plan

  assert {
    condition     = sort(keys(google_cloudfunctions2_function.form.service_config[0].environment_variables)) == tolist(["ALLOWED_ORIGINS", "CHALLENGE_MAX_NUMBER", "SUBMISSIONS_BUCKET"])
    error_message = "plain environment variables must hold names and settings only"
  }
  assert {
    condition     = one(google_cloudfunctions2_function.form.service_config[0].secret_environment_variables).key == "HMAC_KEY" && one(google_cloudfunctions2_function.form.service_config[0].secret_environment_variables).version == "latest"
    error_message = "the HMAC key must come from Secret Manager at runtime"
  }
  assert {
    condition     = tostring(google_secret_manager_secret_version.hmac.secret_data_wo_version) == "1" && google_secret_manager_secret_version.hmac.secret_data == null
    error_message = "the HMAC key must be written with the write-only argument, never stored in the state"
  }
  assert {
    condition     = google_storage_bucket_iam_member.form_creates_submissions.role == "roles/storage.objectCreator"
    error_message = "the form may only create submissions, not read them"
  }
}

run "armor_limits_the_form" {
  command = plan

  assert {
    condition     = one([for r in google_compute_security_policy.form.rule : r.rate_limit_options[0].rate_limit_threshold[0].count if r.action == "rate_based_ban"]) == 20
    error_message = "the form must be rate limited per IP"
  }
  assert {
    condition     = google_compute_security_policy.form.adaptive_protection_config[0].layer_7_ddos_defense_config[0].enable
    error_message = "adaptive protection must be on"
  }
  assert {
    condition     = one(one(google_storage_bucket.submissions.lifecycle_rule).condition).age == 90
    error_message = "submissions must be deleted after the retention period"
  }
}

run "prod_protections" {
  command = plan

  variables {
    environment         = "prod"
    domain              = "www.example.com"
    deletion_protection = true
  }

  assert {
    condition     = !google_storage_bucket.site.force_destroy && !google_storage_bucket.submissions.force_destroy
    error_message = "prod buckets must not be force-destroyed"
  }
}

run "dev_can_be_torn_down" {
  command = plan

  assert {
    condition     = google_storage_bucket.site.force_destroy && google_storage_bucket.submissions.force_destroy
    error_message = "dev buckets can be emptied on destroy"
  }
}

run "rejects_bad_domain" {
  command = plan

  variables {
    domain = "https://www.example.com/"
  }

  expect_failures = [var.domain]
}

run "rejects_bad_project_name" {
  command = plan

  variables {
    project = "Acme_Corp"
  }

  expect_failures = [var.project]
}
