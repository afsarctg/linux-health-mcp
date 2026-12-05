# Three service accounts, no keys anywhere (GitHub gets short-lived tokens through Workload Identity Federation):
#   lhm-vm      runs on the VM: may read the artifacts bucket. Nothing else.
#   lhm-deploy  GitHub, environment `gcp` (main branch only): applies the main stack.
#   lhm-plan    GitHub, pull requests: read-only plan (terraform plan -lock=false).
resource "google_service_account" "vm" {
  account_id   = "lhm-vm"
  display_name = "linux-health-mcp VM"
  depends_on   = [google_project_service.enabled]
}

resource "google_service_account" "deploy" {
  account_id   = "lhm-deploy"
  display_name = "GitHub deployer (environment gcp)"
  depends_on   = [google_project_service.enabled]
}

resource "google_service_account" "plan" {
  account_id   = "lhm-plan"
  display_name = "GitHub planner (pull requests, read-only)"
  depends_on   = [google_project_service.enabled]
}

resource "google_storage_bucket_iam_member" "vm_reads_artifacts" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.vm.member
}

# --- deployer: least privilege for the main stack (VM + wheel objects + state) ---
resource "google_project_iam_member" "deploy_instance_admin" {
  project = var.project_id
  role    = "roles/compute.instanceAdmin.v1"
  member  = google_service_account.deploy.member
}

# Attach a VM to the one subnet, nothing more. Not roles/compute.networkUser: that also grants
# compute.subnetworks.useExternalIp, and an in-use external IPv4 is billed.
resource "google_project_iam_custom_role" "subnet_use" {
  role_id     = "lhmSubnetUse"
  title       = "Use the lhm subnet (no external IP)"
  permissions = ["compute.subnetworks.use"]
}

resource "google_compute_subnetwork_iam_member" "deploy_uses_subnet" {
  subnetwork = google_compute_subnetwork.lhm.name
  region     = var.region
  role       = google_project_iam_custom_role.subnet_use.id
  member     = google_service_account.deploy.member
}

resource "google_service_account_iam_member" "deploy_acts_as_vm" { # only the VM SA, not project-wide
  service_account_id = google_service_account.vm.name
  role               = "roles/iam.serviceAccountUser"
  member             = google_service_account.deploy.member
}

resource "google_storage_bucket_iam_member" "deploy_state" {
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectUser"
  member = google_service_account.deploy.member
}

resource "google_storage_bucket_iam_member" "deploy_artifacts" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectUser"
  member = google_service_account.deploy.member
}

# --- planner: read-only ---
resource "google_project_iam_member" "plan_viewer" {
  project = var.project_id
  role    = "roles/viewer"
  member  = google_service_account.plan.member
}

resource "google_storage_bucket_iam_member" "plan_state" {
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.plan.member
}

resource "google_storage_bucket_iam_member" "plan_artifacts" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.plan.member
}
