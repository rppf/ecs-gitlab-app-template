data "aws_ecr_repository" "shared" {
  name = var.ecr_repository_name
}

data "aws_iam_policy_document" "ecr_push" {
  statement {
    sid       = "ECRAuthorization"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "PushToSharedRepository"
    effect = "Allow"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage"
    ]
    resources = [data.aws_ecr_repository.shared.arn]
  }
}

module "gitlab_ecr_publisher" {
  source = "../modules/gitlab-oidc-role"

  role_name           = "GitLab-ECR-Publisher-${substr(replace(var.gitlab_project_path, "/", "-"), 0, 24)}-${substr(sha1(var.gitlab_project_path), 0, 8)}"
  gitlab_subjects     = ["project_path:${var.gitlab_project_path}:ref_type:branch:ref:develop"]
  policy_json         = data.aws_iam_policy_document.ecr_push.json
  expected_account_id = var.expected_account_id
}

