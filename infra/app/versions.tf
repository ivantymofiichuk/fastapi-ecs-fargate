terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.0"
    }
  }

  # Partial config: bucket/key/region come from backend.hcl (gitignored), which is the bootstrap
  # output `app_backend_config`. Locking is S3-native (use_lockfile), no DynamoDB.
  backend "s3" {}
}
