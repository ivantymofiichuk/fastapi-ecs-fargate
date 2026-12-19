# Credentials come from AWS_PROFILE locally (the Makefile refuses to run without it) or OIDC in CI.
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
