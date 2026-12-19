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
