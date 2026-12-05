variable "project_id" {
  description = "The dedicated project (created by bootstrap.sh). Kept out of the repo: pass with -var or TF_VAR_project_id."
  type        = string
}

variable "billing_account" {
  description = "Billing account id the project is linked to (for the budget). Not committed."
  type        = string
}

variable "region" {
  description = "Always Free e2-micro regions only."
  type        = string
  default     = "us-central1"
  validation {
    condition     = contains(["us-central1", "us-west1", "us-east1"], var.region)
    error_message = "Always Free e2-micro is only in us-west1, us-central1 or us-east1."
  }
}

variable "github_repository_id" {
  description = "Numeric GitHub repository id (gh api repos/OWNER/REPO --jq .id): survives renames, cannot be squatted."
  type        = string
  default     = "1484359592"
}

variable "github_repository_owner_id" {
  description = "Numeric GitHub owner id: pins the owner so a renamed/re-registered account cannot reuse the name."
  type        = string
  default     = "84567138"
}

variable "budget_amount_usd" {
  type    = number
  default = 1
}
