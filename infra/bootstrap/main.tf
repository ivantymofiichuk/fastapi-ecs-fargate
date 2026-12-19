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

  # App-stack IAM lives under its own path. gha-apply may only touch that path, so it can never
  # modify the gha-* roles (path "/") or the permissions boundary (path "/<project>/").
  app_iam_path    = "/${var.project_name}/app/"
  app_role_arns   = "arn:${local.partition}:iam::${local.account_id}:role${local.app_iam_path}*"
  app_policy_arns = "arn:${local.partition}:iam::${local.account_id}:policy${local.app_iam_path}*"

  # The only managed policy gha-apply may attach (ECS task execution role, SPEC §4.3).
  ecs_task_execution_policy_arn = "arn:${local.partition}:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"

  oidc_host = "token.actions.githubusercontent.com"

  # Immutable subject claims embed owner/repo IDs, so a deleted-and-recreated repo with the same name can't match.
  oidc_sub_prefix = coalesce(var.github_oidc_sub_prefix, "repo:${var.github_repo}")
}
