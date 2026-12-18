# Custom-mode VPC with one subnet, used only to reach Cloud SQL on its private IP. Nothing in it has a
# public IP. The consumers do not need it: Pub/Sub pushes to them and they call Google APIs directly.
resource "google_compute_network" "main" {
  name                    = "${local.name}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.apis]
}

# Direct VPC egress of the orders function and the relay job places their interfaces here.
resource "google_compute_subnetwork" "run" {
  name                     = "${local.name}-run"
  network                  = google_compute_network.main.id
  region                   = var.region
  ip_cidr_range            = var.subnet_cidrs.run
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

# Nothing in this VPC accepts inbound connections. The explicit rule duplicates the implied deny so
# that attempts are logged.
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
