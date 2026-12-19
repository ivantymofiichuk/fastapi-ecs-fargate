data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  # Account ID is looked up at apply time, never written in code (public repo).
  state_bucket   = "${var.project_name}-tfstate-${local.account_id}"
  state_key      = "app/terraform.tfstate"
  state_lock_key = "${local.state_key}.tflock"

  ecr_repository_arn = "arn:${local.partition}:ecr:${var.aws_region}:${local.account_id}:repository/${var.project_name}"

  # IAM names the app stack must use so gha-plan and gha-apply can see and manage them.
  iam_role_arns   = "arn:${local.partition}:iam::${local.account_id}:role/${var.project_name}-*"
  iam_policy_arns = "arn:${local.partition}:iam::${local.account_id}:policy/${var.project_name}-*"

  oidc_host = "token.actions.githubusercontent.com"

  # Immutable subject claims embed owner/repo IDs, so a deleted-and-recreated repo with the same name can't match.
  oidc_sub_prefix = coalesce(var.github_oidc_sub_prefix, "repo:${var.github_repo}")
}
