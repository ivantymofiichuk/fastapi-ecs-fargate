# GitHub Actions signs a JWT; STS checks issuer, audience and sub before issuing 1-hour credentials.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

# One trust policy per role: always aud = sts.amazonaws.com, plus an exact list of allowed sub claims.
data "aws_iam_policy_document" "trust" {
  for_each = {
    plan = [
      "${local.oidc_sub_prefix}:pull_request",
      "${local.oidc_sub_prefix}:ref:refs/heads/main",
    ]
    ecr_push = ["${local.oidc_sub_prefix}:ref:refs/heads/main"]
    apply    = ["${local.oidc_sub_prefix}:environment:${var.github_environment}"]
  }

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = each.value
    }
  }
}

# State access shared by plan (read state, write lock) and apply (read/write both).
data "aws_iam_policy_document" "state_read" {
  statement {
    sid       = "ListAppStatePrefix"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["app/*"]
    }
  }

  statement {
    sid       = "ReadAppState"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_key}"]
  }

  statement {
    sid       = "LockAppState"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${aws_s3_bucket.state.arn}/${local.state_lock_key}"]
  }
}
