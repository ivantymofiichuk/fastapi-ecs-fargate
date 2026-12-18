# gha-ecr-push: main branch only. Push to this one repository, nothing else.
resource "aws_iam_role" "gha_ecr_push" {
  name                 = "${var.project_name}-gha-ecr-push"
  description          = "GitHub Actions image push to ECR ${var.project_name} for ${var.github_repo}"
  assume_role_policy   = data.aws_iam_policy_document.trust["ecr_push"].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "gha_ecr_push" {
  # ecr:GetAuthorizationToken has no resource-level permissions; AWS requires "*"
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "PushToProjectRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [local.ecr_repository_arn]
  }
}

resource "aws_iam_role_policy" "gha_ecr_push" {
  name   = "ecr-push-one-repo"
  role   = aws_iam_role.gha_ecr_push.id
  policy = data.aws_iam_policy_document.gha_ecr_push.json
}
