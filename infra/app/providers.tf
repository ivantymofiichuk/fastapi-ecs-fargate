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

# Token from CLOUDFLARE_API_TOKEN only: locally your shell, in CI read from Secrets Manager.
# Never in code, tfvars or state. Plan needs Zone:Read + DNS:Read; apply needs DNS:Edit.
provider "cloudflare" {}
