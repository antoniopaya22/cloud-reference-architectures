# Global external Application Load Balancer: the single public entry point.
#   /api, /api/*  → Cloud Run (serverless NEG), protected by Cloud Armor
#   everything else → SPA bucket through Cloud CDN
resource "google_compute_global_address" "lb" {
  name       = "${local.name}-lb"
  ip_version = "IPV4"
}

resource "google_compute_url_map" "main" {
  name            = "${local.name}-lb"
  default_service = google_compute_backend_bucket.spa.id

  host_rule {
    hosts        = ["*"]
    path_matcher = "app"
  }

  path_matcher {
    name            = "app"
    default_service = google_compute_backend_bucket.spa.id

    path_rule {
      paths   = ["/api", "/api/*"]
      service = google_compute_backend_service.api.id
    }
  }
}

# --- HTTPS (when a domain is set) ------------------------------------------------------------------

# Google-managed certificate: becomes ACTIVE once the domain's A record points to the load balancer IP.
resource "google_compute_managed_ssl_certificate" "main" {
  count = local.https ? 1 : 0

  name = "${local.name}-cert"

  managed {
    domains = [var.domain]
  }
}

resource "google_compute_ssl_policy" "main" {
  count = local.https ? 1 : 0

  name            = "${local.name}-tls"
  profile         = "RESTRICTED"
  min_tls_version = "TLS_1_2"
}

resource "google_compute_target_https_proxy" "main" {
  count = local.https ? 1 : 0

  name             = "${local.name}-https"
  url_map          = google_compute_url_map.main.id
  ssl_certificates = [google_compute_managed_ssl_certificate.main[0].id]
  ssl_policy       = google_compute_ssl_policy.main[0].id
}

resource "google_compute_global_forwarding_rule" "https" {
  count = local.https ? 1 : 0

  name                  = "${local.name}-https"
  ip_address            = google_compute_global_address.lb.id
  ip_protocol           = "TCP"
  port_range            = "443"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  target                = google_compute_target_https_proxy.main[0].id
}

# Port 80 only redirects to HTTPS when there is a certificate.
resource "google_compute_url_map" "redirect" {
  count = local.https ? 1 : 0

  name = "${local.name}-redirect"

  default_url_redirect {
    https_redirect         = true
    redirect_response_code = "MOVED_PERMANENTLY_DEFAULT"
    strip_query            = false
  }
}

# --- HTTP ------------------------------------------------------------------------------------------

# With a domain: redirect to HTTPS. Without one: serves the application in clear text (trials only).
resource "google_compute_target_http_proxy" "main" {
  name    = "${local.name}-http"
  url_map = local.https ? google_compute_url_map.redirect[0].id : google_compute_url_map.main.id
}

resource "google_compute_global_forwarding_rule" "http" {
  name                  = "${local.name}-http"
  ip_address            = google_compute_global_address.lb.id
  ip_protocol           = "TCP"
  port_range            = "80"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  target                = google_compute_target_http_proxy.main.id
}
