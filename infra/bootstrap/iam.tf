# Three service accounts, no keys anywhere (GitHub gets short-lived tokens through Workload Identity Federation):
#   lhm-vm      runs on the VM: may read the artifacts bucket. Nothing else.
#   lhm-deploy  GitHub, environment `gcp` (main branch only): applies the main stack.
#   lhm-plan    GitHub, pull requests: read-only plan (compute.viewer + main-state/artifact reads) (terraform plan -lock=false).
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
# Not roles/compute.instanceAdmin.v1 (project-wide, includes addAccessConfig, setMachineType, attachDisk, ...).
# Only what creating, updating and deleting the one VM needs (taken from real applies as this SA), and the binding is
# conditioned to the instance and boot disk named lhm-1: at most one VM and one disk. Nothing here can attach an
# external IP, change the machine type or create other resource types.
resource "google_project_iam_custom_role" "vm_deployer" {
  role_id = "lhmVmDeployer"
  title   = "Deploy the lhm-1 VM only"
  permissions = [
    "compute.instances.create",
    "compute.instances.get",
    "compute.instances.delete",
    "compute.instances.setMetadata",
    "compute.instances.setLabels",
    "compute.instances.setTags",
    "compute.instances.setServiceAccount",
    "compute.instances.start",
    "compute.instances.stop",
    "compute.disks.create",
    "compute.disks.get",
    "compute.disks.delete",
    "compute.zoneOperations.get",
    "compute.machineTypes.get",
  ]
}

resource "google_project_iam_member" "deploy_vm" {
  project = var.project_id
  role    = google_project_iam_custom_role.vm_deployer.id
  member  = google_service_account.deploy.member
  condition {
    title      = "only-lhm-1"
    expression = <<-CEL
      (resource.type != "compute.googleapis.com/Instance" || resource.name.endsWith("/instances/lhm-1")) &&
      (resource.type != "compute.googleapis.com/Disk" || resource.name.endsWith("/disks/lhm-1"))
    CEL
  }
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

# State bucket: CI may touch only the main stack's objects (prefix main/), never bootstrap/ (which manages CI's own
# permissions). Object grants are IAM-conditioned on the object name. The GCS backend also lists objects (bucket-level
# call, so an object-name condition cannot match it): a separate list-only custom role covers that. Listing shows
# names, not contents.
locals {
  main_state_prefix = "projects/_/buckets/${google_storage_bucket.tfstate.name}/objects/main/"
}

resource "google_project_iam_custom_role" "state_list" {
  role_id     = "lhmStateList"
  title       = "List objects (Terraform GCS backend)"
  permissions = ["storage.objects.list"]
}

resource "google_storage_bucket_iam_member" "deploy_state_list" {
  bucket = google_storage_bucket.tfstate.name
  role   = google_project_iam_custom_role.state_list.id
  member = google_service_account.deploy.member
}

resource "google_storage_bucket_iam_member" "deploy_state" {
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectUser"
  member = google_service_account.deploy.member
  condition {
    title      = "main-state-only"
    expression = "resource.name.startsWith(\"${local.main_state_prefix}\")"
  }
}

resource "google_storage_bucket_iam_member" "deploy_artifacts" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectUser"
  member = google_service_account.deploy.member
}

# --- planner: read-only ---
# Not roles/viewer: buckets carry default convenience bindings (projectViewer -> legacyObjectReader), so a project
# viewer could read the bootstrap state. Compute read access is all the main stack's plan needs.
resource "google_project_iam_member" "plan_viewer" {
  project = var.project_id
  role    = "roles/compute.viewer"
  member  = google_service_account.plan.member
}

resource "google_storage_bucket_iam_member" "plan_state_list" {
  bucket = google_storage_bucket.tfstate.name
  role   = google_project_iam_custom_role.state_list.id
  member = google_service_account.plan.member
}

resource "google_storage_bucket_iam_member" "plan_state" {
  bucket = google_storage_bucket.tfstate.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.plan.member
  condition {
    title      = "main-state-only"
    expression = "resource.name.startsWith(\"${local.main_state_prefix}\")"
  }
}

resource "google_storage_bucket_iam_member" "plan_artifacts" {
  bucket = google_storage_bucket.artifacts.name
  role   = "roles/storage.objectViewer"
  member = google_service_account.plan.member
}
