# Network guard rails live HERE (applied locally by the project owner), not in the CI-applied main stack:
# the GitHub deployer identity cannot create or change firewall rules, so a compromised workflow cannot open a port.
resource "google_compute_network" "lhm" {
  name                    = "lhm"
  auto_create_subnetworks = false
  depends_on              = [google_project_service.enabled]
}

resource "google_compute_subnetwork" "lhm" {
  name                     = "lhm-${var.region}"
  network                  = google_compute_network.lhm.id
  region                   = var.region
  ip_cidr_range            = "10.10.0.0/28"
  private_ip_google_access = true # Cloud Storage without an external IP (no Cloud NAT: NAT and external IPv4 are billed)
}

# Only Google IAP's TCP-forwarding range may reach SSH (OS Login + IAP identity checks happen before this).
resource "google_compute_firewall" "iap_ssh" {
  name          = "lhm-allow-iap-ssh"
  network       = google_compute_network.lhm.id
  direction     = "INGRESS"
  priority      = 1000
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["lhm"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

# Explicit deny for everything else (the implied deny would do the same; this makes it visible and testable).
resource "google_compute_firewall" "deny_all_ingress" {
  name          = "lhm-deny-all-ingress"
  network       = google_compute_network.lhm.id
  direction     = "INGRESS"
  priority      = 65000
  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }
}
