# gha-apply: only a job running in the protected GitHub Environment (required reviewers) can assume it.
# TODO(milestone 4): tighten to the exact actions and Project-tag conditions once infra/app exists.
resource "aws_iam_role" "gha_apply" {
  name                 = "${var.project_name}-gha-apply"
  description          = "GitHub Actions gated terraform apply for ${var.github_repo} (environment ${var.github_environment})"
  assume_role_policy   = data.aws_iam_policy_document.trust["apply"].json
  max_session_duration = 3600
}

data "aws_iam_policy_document" "gha_apply" {
  source_policy_documents = [data.aws_iam_policy_document.state_read.json]

  statement {
    sid       = "WriteAppState"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}"]
  }

  # Networking only (VPC, subnets, IGW, routes, SGs, ENIs, tags): no instances, volumes or AMIs.
  # temporary service-scoped wildcards for the app stack; tightened in milestone 4
  statement {
    sid = "ManageAppNetworking"
    actions = [
      "ec2:Describe*",
      "ec2:*Vpc*",
      "ec2:*Subnet*",
      "ec2:*InternetGateway*",
      "ec2:*RouteTable*",
      "ec2:*Route",
      "ec2:*SecurityGroup*",
      "ec2:*NetworkInterface*",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]
    resources = ["*"]
  }

  # temporary service-scoped wildcards for the app stack; tightened in milestone 4
  statement {
    sid = "ManageAppServices"
    actions = [
      "acm:*",
      "ecs:*",
      "elasticloadbalancing:*",
      "logs:*",
    ]
    resources = ["*"]
  }

  # ecr:GetAuthorizationToken has no resource-level permissions; AWS requires "*"
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid       = "ManageProjectRepository"
    actions   = ["ecr:*"]
    resources = [local.ecr_repository_arn]
  }

  statement {
    sid = "ManageProjectIam"
    actions = [
      "iam:AttachRolePolicy",
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:CreateRole",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:GetPolicy",
      "iam:GetPolicyVersion",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:ListPolicyVersions",
      "iam:ListRolePolicies",
      "iam:ListRoleTags",
      "iam:PutRolePolicy",
      "iam:TagPolicy",
      "iam:TagRole",
      "iam:UntagPolicy",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:UpdateRole",
    ]
    resources = [local.iam_role_arns, local.iam_policy_arns]
  }

  statement {
    sid       = "PassProjectRolesToEcsTasks"
    actions   = ["iam:PassRole"]
    resources = [local.iam_role_arns]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid       = "CreateServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["arn:${local.partition}:iam::${local.account_id}:role/aws-service-role/*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "ecs.amazonaws.com",
        "elasticloadbalancing.amazonaws.com",
      ]
    }
  }

  statement {
    sid       = "ReadCloudflareApplyToken"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.cloudflare["apply"].arn]
  }
}

resource "aws_iam_role_policy" "gha_apply" {
  name   = "apply-app-stack"
  role   = aws_iam_role.gha_apply.id
  policy = data.aws_iam_policy_document.gha_apply.json
}
