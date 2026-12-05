# Values for GitHub repository VARIABLES (not secrets, but kept out of the public repo): see docs/cloud-gcp.md.
output "GCP_PROJECT_ID" { value = var.project_id }
output "GCP_REGION" { value = var.region }
output "GCP_TF_STATE_BUCKET" { value = google_storage_bucket.tfstate.name }
output "GCP_WIF_PROVIDER" { value = google_iam_workload_identity_pool_provider.github.name }
output "GCP_DEPLOY_SA" { value = google_service_account.deploy.email }
output "GCP_PLAN_SA" { value = google_service_account.plan.email }
output "artifacts_bucket" { value = google_storage_bucket.artifacts.name }
output "vm_service_account" { value = google_service_account.vm.email }
output "subnetwork" { value = google_compute_subnetwork.lhm.self_link }
output "budget_id" { value = google_billing_budget.project.id }
