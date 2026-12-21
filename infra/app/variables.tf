variable "aws_region" {
  description = "Region for the app stack. Must match the bootstrap stack (CI roles are scoped to it)."
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for resource names, ECR repository name and Project tag. Must match bootstrap."
  type        = string
  default     = "fastapi-ecs-fargate"
}

variable "github_repo" {
  description = "owner/repo, used for the Repo tag."
  type        = string
}

variable "owner" {
  description = "Value of the Owner tag."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR. Two /24 public subnets are carved from it."
  type        = string
  default     = "10.0.0.0/16"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) <= 22
    error_message = "Use a valid IPv4 CIDR of /22 or larger."
  }
}

variable "image_tag" {
  description = "Image tag to run: the git SHA pushed to ECR. Passed per deploy (make deploy IMAGE_TAG=<sha>), never \"latest\"."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{7,40}$", var.image_tag))
    error_message = "Use a git SHA (7-40 lowercase hex chars); tags are immutable and \"latest\" is not allowed."
  }
}

variable "container_cpu" {
  description = "Fargate task CPU units (256 = 0.25 vCPU)."
  type        = number
  default     = 256
}

variable "container_memory" {
  description = "Fargate task memory in MiB. Must be a valid pairing with container_cpu."
  type        = number
  default     = 512
}

variable "desired_count" {
  description = "Number of tasks."
  type        = number
  default     = 1

  validation {
    condition     = var.desired_count >= 0 && var.desired_count <= 2
    error_message = "0-2 tasks: autoscaling and more tasks are out of scope (SPEC §1)."
  }
}

variable "use_spot" {
  description = "Run on FARGATE_SPOT (about 70% cheaper, 2-minute interruption notice) instead of FARGATE."
  type        = bool
  default     = true
}

variable "domain_name" {
  description = "App hostname on your Cloudflare zone, e.g. app.example.com. Keep it in terraform.tfvars (gitignored)."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z]{2,}$", var.domain_name))
    error_message = "Use a lowercase hostname like app.example.com (no scheme, no trailing dot)."
  }
}

variable "cloudflare_zone_id" {
  description = "Cloudflare zone ID of the domain (dashboard: domain Overview, right sidebar)."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{32}$", var.cloudflare_zone_id))
    error_message = "A Cloudflare zone ID is 32 lowercase hex characters."
  }
}
