terraform {
  required_version = ">= 1.10"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
  # First apply runs with a local backend (bootstrap.sh writes backend_override.tf, because the bucket does not exist
  # yet); the state then moves into the bucket this stack creates: terraform init -migrate-state -backend-config=...
  backend "gcs" {
    prefix = "bootstrap"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  # Billing Budgets API calls are made with user credentials; bill the quota to this project.
  user_project_override = true
  billing_project       = var.project_id
}
