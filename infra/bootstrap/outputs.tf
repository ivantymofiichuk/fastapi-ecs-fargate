output "state_bucket" {
  description = "S3 bucket for infra/app state."
  value       = aws_s3_bucket.state.id
}

output "app_backend_config" {
  description = "Paste into infra/app/backend.hcl (gitignored) for `terraform init -backend-config=backend.hcl`."
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.id}"
    key          = "${local.state_key}"
    region       = "${var.aws_region}"
    encrypt      = true
    use_lockfile = true
  EOT
}

output "gha_plan_role_arn" {
  description = "Set as repo variable AWS_PLAN_ROLE_ARN."
  value       = aws_iam_role.gha_plan.arn
}

output "gha_ecr_push_role_arn" {
  description = "Set as repo variable AWS_ECR_PUSH_ROLE_ARN (milestone 6)."
  value       = aws_iam_role.gha_ecr_push.arn
}

output "gha_apply_role_arn" {
  description = "Set as environment variable AWS_APPLY_ROLE_ARN on the protected Environment (milestone 5)."
  value       = aws_iam_role.gha_apply.arn
}

output "cloudflare_secret_names" {
  description = "Fill these with `aws secretsmanager put-secret-value` after the first apply."
  value       = { for k, s in aws_secretsmanager_secret.cloudflare : k => s.name }
}

output "app_iam_path" {
  description = "IAM path every infra/app role must use (gha-apply can only manage roles under it)."
  value       = local.app_iam_path
}

output "app_permissions_boundary_arn" {
  description = "Permissions boundary every infra/app role must set (permissions_boundary)."
  value       = aws_iam_policy.app_boundary.arn
}
