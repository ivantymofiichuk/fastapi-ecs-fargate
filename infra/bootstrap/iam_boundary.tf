# Permissions boundary for every app-stack role (ECS task and execution roles). gha-apply may only
# create or edit roles that carry it, so even a role it writes can never do more than this.
# It sits at path /<project>/, outside the app path, so gha-apply cannot change it.
resource "aws_iam_policy" "app_boundary" {
  name        = "${var.project_name}-app-boundary"
  path        = "/${var.project_name}/"
  description = "Permissions boundary for ${var.project_name} app-stack roles"
  policy      = data.aws_iam_policy_document.app_boundary.json
}

data "aws_iam_policy_document" "app_boundary" {
  # ecr:GetAuthorizationToken has no resource-level permissions; AWS requires "*"
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PullProjectImage"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
    ]
    resources = [local.ecr_repository_arn]
  }

  statement {
    sid       = "WriteProjectLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:${local.partition}:logs:${var.aws_region}:${local.account_id}:log-group:/ecs/${var.project_name}:*"]
  }

  # For future app secrets via the task definition `secrets` block (SPEC §5).
  statement {
    sid       = "ReadAppSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = ["arn:${local.partition}:secretsmanager:${var.aws_region}:${local.account_id}:secret:${var.project_name}/app/*"]
  }
}
