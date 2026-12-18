variable "aws_region" {
  description = "Region for the state bucket, roles' scoped resources, secrets and the app stack."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for resource names. Also the ECR repository name and the Project tag."
  type        = string
  default     = "fastapi-ecs-fargate"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,27}$", var.project_name))
    error_message = "Lowercase letters, digits and hyphens, 3-28 chars (keeps the bucket name under 63)."
  }
}

variable "github_repo" {
  description = "GitHub repository allowed to assume the CI roles, as owner/repo."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repo))
    error_message = "Use the owner/repo form."
  }
}

variable "github_environment" {
  description = "Protected GitHub Environment (required reviewers) that may assume gha-apply."
  type        = string
  default     = "dev"
}

variable "owner" {
  description = "Value of the Owner tag."
  type        = string
}

variable "budget_limit_usd" {
  description = "Monthly AWS Budgets limit in USD."
  type        = number
  default     = 30
}

variable "budget_email" {
  description = "Email for budget alerts. Set it in terraform.tfvars (gitignored) or TF_VAR_budget_email; never commit it."
  type        = string
  sensitive   = true
}

variable "secret_recovery_days" {
  description = "Recovery window for the Cloudflare token secrets (0 deletes immediately, which allows re-bootstrapping right after a nuke)."
  type        = number
  default     = 7
}
