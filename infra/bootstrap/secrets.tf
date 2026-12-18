# Cloudflare API tokens for CI. Terraform creates the empty secrets only; the owner puts the values in with
#   aws secretsmanager put-secret-value --secret-id <name> --secret-string "$TOKEN"
# so token values never reach git, tfvars or Terraform state.
#   plan:  read-only token (Zone:Read, DNS:Read), readable only by gha-plan
#   apply: edit token (Zone:Read, DNS:Edit), readable only by gha-apply
#trivy:ignore:AVD-AWS-0098 default aws/secretsmanager key is enough for a demo; a CMK adds $1/mo and key policy upkeep
resource "aws_secretsmanager_secret" "cloudflare" {
  for_each = {
    plan  = "Cloudflare read-only API token for terraform plan in CI"
    apply = "Cloudflare DNS edit API token for gated terraform apply in CI"
  }

  name                    = "${var.project_name}/cloudflare/${each.key}-token"
  description             = each.value
  recovery_window_in_days = var.secret_recovery_days
}
