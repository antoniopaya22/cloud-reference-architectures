# The SPA build (index.html + hashed assets) lives in a bucket behind the load balancer with Cloud CDN.
resource "random_id" "spa_bucket" {
  byte_length = 3
}

resource "google_storage_bucket" "spa" {
  name                        = "${local.name}-spa-${random_id.spa_bucket.hex}"
  location                    = local.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  force_destroy               = !var.deletion_protection

  # Backend buckets honour the website settings: "/" serves index.html, and unknown paths
  # (client-side routes such as /orders/42) get index.html so the SPA router can take over.
  website {
    main_page_suffix = "index.html"
    not_found_page   = "index.html"
  }

  # Keeps the previous build: roll back by copying the noncurrent objects back.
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

  # checkov:skip=CKV_GCP_114:The SPA is public by nature; the load balancer reads it as allUsers (see spa_public_read).
  # checkov:skip=CKV_GCP_62:Requests are logged once at the load balancer; bucket access logs would duplicate them.
}

# Backend buckets fetch objects anonymously, so the objects must be publicly readable.
# Only built static files go here: never upload anything that is not meant for every visitor.
resource "google_storage_bucket_iam_member" "spa_public_read" {
  bucket = google_storage_bucket.spa.name
  role   = "roles/storage.objectViewer"
  member = "allUsers"

  # checkov:skip=CKV_GCP_28:Public static assets of the SPA, served through Cloud CDN; the bucket holds nothing else.
}

resource "google_compute_backend_bucket" "spa" {
  name        = "${local.name}-spa"
  bucket_name = google_storage_bucket.spa.name
  enable_cdn  = true

  compression_mode = "AUTOMATIC"

  # Hashed assets are cached for a long time; index.html should be uploaded with
  # Cache-Control: no-cache so a new build is visible at once.
  cdn_policy {
    cache_mode        = "CACHE_ALL_STATIC"
    default_ttl       = 3600
    client_ttl        = 3600
    max_ttl           = 86400
    serve_while_stale = 86400
    negative_caching  = true
  }

  custom_response_headers = [
    "Strict-Transport-Security: max-age=31536000; includeSubDomains",
    "X-Content-Type-Options: nosniff",
    "X-Frame-Options: DENY",
    "Referrer-Policy: strict-origin-when-cross-origin",
  ]
}
