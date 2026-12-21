data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition

  container_name = "app"
  container_port = 8000
  log_group_name = "/ecs/${var.project_name}"

  # Created by infra/bootstrap. gha-apply may only create roles under this path that carry this
  # boundary, so both are required on every IAM role in this stack.
  app_iam_path                 = "/${var.project_name}/app/"
  app_permissions_boundary_arn = "arn:${local.partition}:iam::${local.account_id}:policy/${var.project_name}/${var.project_name}-app-boundary"
}
