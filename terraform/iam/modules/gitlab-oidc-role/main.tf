data "aws_iam_openid_connect_provider" "gitlab" {
  url = var.gitlab_oidc_issuer
}

data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.gitlab.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${var.gitlab_oidc_host}:aud"
      values   = [var.gitlab_oidc_audience]
    }

    condition {
      test     = "StringEquals"
      variable = "${var.gitlab_oidc_host}:sub"
      values   = var.gitlab_subjects
    }
  }
}

data "aws_caller_identity" "current" {}

resource "aws_iam_role" "this" {
  name                 = var.role_name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600

  lifecycle {
    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Wrong AWS account: expected ${var.expected_account_id}, but the current credentials belong to ${data.aws_caller_identity.current.account_id}. Re-run with credentials for the intended account."
    }
  }
}

resource "aws_iam_role_policy" "this" {
  name   = "${var.role_name}-permissions"
  role   = aws_iam_role.this.id
  policy = var.policy_json
}
