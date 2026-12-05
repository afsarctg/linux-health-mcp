# One Always Free VM that checks its OWN host with linux-health-mcp on a systemd timer.
# Cost guard rails are constants here, not variables: e2-micro, pd-standard <= 30 GB, standard (non-preemptible)
# provisioning, no GPU, NO external IP (an in-use external IPv4 costs $0.005/h beyond 1 free hour a month; see
# docs/cloud-gcp.md), no load balancer, no NAT. Network, firewall and service accounts come from infra/bootstrap.
locals {
  machine_type    = "e2-micro"
  disk_type       = "pd-standard"
  disk_size_gb    = 10
  bucket          = "${var.project_id}-artifacts"
  vm_sa           = "lhm-vm@${var.project_id}.iam.gserviceaccount.com"
  subnetwork      = "projects/${var.project_id}/regions/${var.region}/subnetworks/lhm-${var.region}"
  wheels          = sort(tolist(fileset("${path.module}/wheelhouse", "*.whl")))
  requirements    = file("${path.module}/files/requirements.txt")
  uv_requirements = file("${path.module}/files/uv-requirements.txt")
  expected_wheels = length(regexall("(?m)^[a-z0-9]", local.requirements)) + length(regexall("(?m)^[a-z0-9]", local.uv_requirements))
}

data "google_compute_image" "debian" { # newest Debian 13 (free image, Python 3.13); a new image = a fresh VM on apply
  family  = "debian-13"
  project = "debian-cloud"
}

resource "google_storage_bucket_object" "wheel" {
  for_each = toset(local.wheels)
  bucket   = local.bucket
  name     = "wheels/${each.value}"
  source   = "${path.module}/wheelhouse/${each.value}"
}

resource "google_compute_instance" "lhm" {
  name         = "lhm-1"
  zone         = var.zone
  machine_type = local.machine_type
  tags         = ["lhm"]
  labels       = { app = "linux-health-mcp", tier = "always-free" }

  boot_disk {
    auto_delete = true
    initialize_params {
      image = data.google_compute_image.debian.self_link
      type  = local.disk_type
      size  = local.disk_size_gb
    }
  }

  network_interface {
    subnetwork = local.subnetwork
    stack_type = "IPV4_ONLY"
    # no access_config block = no external IP
  }

  scheduling {
    provisioning_model  = "STANDARD"
    preemptible         = false
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  service_account {
    email  = local.vm_sa
    scopes = ["https://www.googleapis.com/auth/devstorage.read_only"]
  }

  metadata = {
    enable-oslogin         = "TRUE"
    block-project-ssh-keys = "TRUE"
    serial-port-enable     = "FALSE"
  }

  metadata_startup_script = templatefile("${path.module}/files/startup.sh.tftpl", {
    bucket          = local.bucket
    wheels          = join(" ", local.wheels)
    requirements    = trimspace(local.requirements)
    uv_requirements = trimspace(local.uv_requirements)
    report_py       = trimspace(file("${path.module}/files/lhm_report.py"))
  })

  allow_stopping_for_update = true
  deletion_protection       = false

  lifecycle {
    precondition {
      condition     = length(local.wheels) == local.expected_wheels
      error_message = "infra/main/wheelhouse is missing wheels: run infra/main/build-wheelhouse.sh first."
    }
  }

  depends_on = [google_storage_bucket_object.wheel]
}

output "instance" { value = google_compute_instance.lhm.name }
output "zone" { value = google_compute_instance.lhm.zone }
output "image" { value = data.google_compute_image.debian.name }
