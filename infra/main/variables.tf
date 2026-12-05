variable "project_id" {
  description = "Dedicated project (GitHub repository variable GCP_PROJECT_ID; never hard-coded)."
  type        = string
}

variable "region" {
  type    = string
  default = "us-central1"
  validation {
    condition     = contains(["us-central1", "us-west1", "us-east1"], var.region)
    error_message = "Always Free e2-micro is only in us-west1, us-central1 or us-east1."
  }
}

variable "zone" {
  type    = string
  default = "us-central1-a"
  validation {
    condition     = can(regex("^(us-central1|us-west1|us-east1)-[a-z]$", var.zone))
    error_message = "Zone must be in an Always Free region (us-west1, us-central1, us-east1)."
  }
}
