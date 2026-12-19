# gha-plan: PRs and main. Read-only on the app stack's services, read state, write only the lock file.
resource "aws_iam_role" "gha_plan" {
  name                 = "${var.project_name}-gha-plan"
  description          = "GitHub Actions terraform plan (read-only) for ${var.github_repo}"
  assume_role_policy   = data.aws_iam_policy_document.trust["plan"].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "gha_plan" {
  source_policy_documents = [data.aws_iam_policy_document.state_read.json]

  # Describe/List calls for these services don't support resource-level permissions.
  statement {
    sid = "ReadAppStackServices"
    actions = [
      "acm:DescribeCertificate",
      "acm:ListCertificates",
      "acm:ListTagsForCertificate",
      "ec2:Describe*",
      "ecr:DescribeImages",
      "ecr:DescribeRepositories",
      "ecr:GetLifecyclePolicy",
      "ecr:GetRepositoryPolicy",
      "ecr:ListTagsForResource",
      "ecs:Describe*",
      "ecs:List*",
      "elasticloadbalancing:Describe*",
      "logs:DescribeLogGroups",
      "logs:ListTagsForResource",
      "logs:ListTagsLogGroup",
    ]
    resources = ["*"]
  }

  statement {
    sid = "ReadProjectIam"
    actions = [
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListPolicyVersions",
      "iam:ListRolePolicies",
      "iam:ListRoleTags",
    ]
    resources = [
      local.app_role_arns,
      local.app_policy_arns,
      aws_iam_policy.app_boundary.arn,
      local.ecs_task_execution_policy_arn,
    ]
  }

  statement {
    sid       = "ReadCloudflarePlanToken"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.cloudflare["plan"].arn]
  }
}

resource "aws_iam_role_policy" "gha_plan" {
  name   = "plan-read-only"
  role   = aws_iam_role.gha_plan.id
  policy = data.aws_iam_policy_document.gha_plan.json
}
