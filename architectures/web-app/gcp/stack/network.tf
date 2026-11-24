# Custom-mode VPC: only the ranges this stack uses. Nothing in it has a public IP;
# the only public entry point is the global load balancer.
resource "google_compute_network" "main" {
  name                    = "${local.name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

# Cloud Run Direct VPC egress places instance interfaces here (two IPs per instance while scaling).
resource "google_compute_subnetwork" "run" {
  name                     = "${local.name}-run"
  network                  = google_compute_network.main.id
  region                   = local.region
  ip_cidr_range            = var.subnet_cidrs.run
  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# Memorystore creates its Private Service Connect endpoints in this subnet.
resource "google_compute_subnetwork" "psc" {
  name                     = "${local.name}-psc"
  network                  = google_compute_network.main.id
  region                   = local.region
  ip_cidr_range            = var.subnet_cidrs.psc
  private_ip_google_access = true

  log_config {
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# Private Service Access: a range peered to Google's service network, where Cloud SQL gets its private IP.
resource "google_compute_global_address" "services" {
  name          = "${local.name}-services"
  network       = google_compute_network.main.id
  purpose       = "VPC_PEERING"
  address_type  = "INTERNAL"
  address       = split("/", var.subnet_cidrs.services)[0]
  prefix_length = tonumber(split("/", var.subnet_cidrs.services)[1])
}

resource "google_service_networking_connection" "services" {
  network                 = google_compute_network.main.id
  service                 = "servicenetworking.googleapis.com"
  reserved_peering_ranges = [google_compute_global_address.services.name]

  # Cloud SQL keeps producer resources on the peering for a while after the instance is gone;
  # this removes the peering instead so `destroy` can delete the VPC.
  deletion_policy = "REMOVE_PEERING"
}

# Lets Memorystore create PSC endpoints in this VPC automatically.
resource "google_network_connectivity_service_connection_policy" "memorystore" {
  name          = "${local.name}-memorystore"
  location      = local.region
  service_class = "gcp-memorystore"
  network       = google_compute_network.main.id

  psc_config {
    subnetworks = [google_compute_subnetwork.psc.id]
  }
}

# Nothing in this VPC accepts inbound connections (Cloud Run, Cloud SQL and Memorystore are reached
# through Google-managed paths). The explicit rule duplicates the implied deny so that attempts are logged.
resource "google_compute_firewall" "deny_ingress" {
  name      = "${local.name}-deny-ingress"
  network   = google_compute_network.main.id
  direction = "INGRESS"
  priority  = 65000

  source_ranges = ["0.0.0.0/0"]

  deny {
    protocol = "all"
  }

  log_config {
    metadata = "EXCLUDE_ALL_METADATA"
  }
}
