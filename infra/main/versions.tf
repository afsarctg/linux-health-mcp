terraform {
  required_version = ">= 1.10"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 8.12"
    }
  }
  backend "gcs" {
    prefix = "main" # bucket passed at init: -backend-config="bucket=<GCP_TF_STATE_BUCKET>"
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
}
