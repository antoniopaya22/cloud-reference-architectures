# Private bucket with the built site. Only the load balancer reads it (Cloud CDN backend buckets).
# Layout written by CI (README):
#   assets/…            hashed files, shared by every release, never deleted by a deploy
#   releases/<id>/…     HTML and every other file of one build; never modified after upload
#   _errors/404.html    the not-found page
resource "google_storage_bucket" "site" {
  name                        = "${local.name}-site-${local.suffix}"
  location                    = local.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced" # no allUsers, ever: visitors go through the load balancer
  force_destroy               = !var.deletion_protection

  # Backend buckets honour the website settings: /releases/<id>/blog/ serves blog/index.html, and a
  # missing object returns the 404 page.
  website {
    main_page_suffix = "index.html"
    not_found_page   = "_errors/404.html"
  }

  # Releases are immutable prefixes, so rollback needs no old versions; versioning is a safety net
  # against an accidental overwrite, kept for a few generations.
  versioning {
    enabled = true
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 3
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }

  # checkov:skip=CKV_GCP_62:Requests are logged once at the load balancer; bucket access logs would duplicate them.
}

# Private buckets behind a backend bucket: Google's docs name the load balancer's service agent as the
# identity that reads them (with the FORCE_CACHE_ALL cache mode used below).
resource "google_storage_bucket_iam_member" "site_lb_read" {
  bucket = google_storage_bucket.site.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:service-${data.google_project.current.number}@https-lb.iam.gserviceaccount.com"

  depends_on = [google_compute_backend_bucket.pages, google_compute_backend_bucket.assets]
}

# Hashed assets never change under the same name: a year at the edge and in the browser.
# FORCE_CACHE_ALL ignores the "private, max-age=0" Cloud Storage sends for non-public objects.
resource "google_compute_backend_bucket" "assets" {
  name                    = "${local.name}-assets"
  description             = "Content-hashed assets of every release"
  bucket_name             = google_storage_bucket.site.name
  enable_cdn              = true
  compression_mode        = "AUTOMATIC"
  custom_response_headers = local.security_headers

  cdn_policy {
    cache_mode        = "FORCE_CACHE_ALL"
    default_ttl       = 31536000
    client_ttl        = 31536000
    serve_while_stale = 86400
    negative_caching  = true
    negative_caching_policy {
      code = 404
      ttl  = 60
    }
  }
}

# Pages: kept at the edge for html_cache_seconds; client_ttl 0 makes browsers revalidate every visit.
resource "google_compute_backend_bucket" "pages" {
  name                    = "${local.name}-pages"
  description             = "HTML and other unhashed files of the live release"
  bucket_name             = google_storage_bucket.site.name
  enable_cdn              = true
  compression_mode        = "AUTOMATIC"
  custom_response_headers = local.security_headers

  cdn_policy {
    cache_mode       = "FORCE_CACHE_ALL"
    default_ttl      = var.html_cache_seconds
    client_ttl       = 0
    negative_caching = true
    negative_caching_policy {
      code = 404
      ttl  = 60
    }
  }
}
