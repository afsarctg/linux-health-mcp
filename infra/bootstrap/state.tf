# Terraform state for both stacks. Same region as the VM; Always Free covers 5 GB-months of regional storage in
# us-east1/us-west1/us-central1 (free-cloud-features, fetched 2026-12-06). State is a few KB.
resource "google_storage_bucket" "tfstate" {
  name                        = "${var.project_id}-tfstate"
  location                    = upper(var.region)
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  versioning {
    enabled = true
  }
  lifecycle_rule { # keep old state versions bounded
    condition {
      num_newer_versions = 10
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }
}

# Hash-pinned wheels the VM installs from (the VM has no internet route; it reaches Cloud Storage through
# Private Google Access). Written by the main stack, read by the VM's service account only.
resource "google_storage_bucket" "artifacts" {
  name                        = "${var.project_id}-artifacts"
  location                    = upper(var.region)
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
}
