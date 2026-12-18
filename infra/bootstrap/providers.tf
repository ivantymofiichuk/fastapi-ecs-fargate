# Credentials come from AWS_PROFILE (the Makefile refuses to run without it).
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project_name
      Environment = "demo"
      ManagedBy   = "terraform"
      Repo        = var.github_repo
      Owner       = var.owner
    }
  }
}
