data "aws_caller_identity" "current" {}

locals {
  app_policy_suffix = substr(sha1(var.gitlab_project_path), 0, 8)

  # Derive region and account from the configured cluster ARN so task definition
  # permissions cannot drift away from the services this project deploys.
  ecs_region     = element(split(":", var.ecs_cluster_arn), 3)
  ecs_account_id = element(split(":", var.ecs_cluster_arn), 4)
  task_definition_arns = [
    for family in var.task_definition_families :
    "arn:aws:ecs:${local.ecs_region}:${local.ecs_account_id}:task-definition/${family}:*"
  ]
}

data "aws_iam_policy_document" "ecs_deploy" {
  statement {
    # RegisterTaskDefinition does not support resource-level permissions.
    sid       = "RegisterTaskDefinitions"
    effect    = "Allow"
    actions   = ["ecs:RegisterTaskDefinition"]
    resources = ["*"]
  }

  statement {
    sid       = "DescribeOnlyApplicationTaskDefinitions"
    effect    = "Allow"
    actions   = ["ecs:DescribeTaskDefinition"]
    resources = local.task_definition_arns
  }

  statement {
    sid       = "DescribeOnlyConfiguredServices"
    effect    = "Allow"
    actions   = ["ecs:DescribeServices"]
    resources = var.ecs_service_arns
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [var.ecs_cluster_arn]
    }
  }

  statement {
    sid       = "UpdateOnlyConfiguredServices"
    effect    = "Allow"
    actions   = ["ecs:UpdateService"]
    resources = var.ecs_service_arns
    condition {
      test     = "ArnEquals"
      variable = "ecs:cluster"
      values   = [var.ecs_cluster_arn]
    }
  }

  statement {
    sid       = "PassOnlyApplicationTaskRoles"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = var.task_and_execution_role_arns
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }
}

module "gitlab_ecs_deployer" {
  source = "../modules/gitlab-oidc-role"

  role_name           = "GitLab-ECS-Deploy-DEV-${substr(replace(var.gitlab_project_path, "/", "-"), 0, 24)}-${local.app_policy_suffix}"
  gitlab_subjects     = ["project_path:${var.gitlab_project_path}:ref_type:branch:ref:develop"]
  policy_json         = data.aws_iam_policy_document.ecs_deploy.json
  expected_account_id = var.expected_account_id
}

# Attach the ECR read policy to the existing task execution role.
# Its trust policy and other permissions are intentionally left untouched.
resource "aws_iam_role_policy" "shared_ecr_pull" {
  # Several application repositories can share one execution role, and inline
  # policy names must be unique per role, so include the project hash.
  name = "PullFromSharedECR-${local.app_policy_suffix}"
  role = var.ecs_task_execution_role_name

  lifecycle {
    # Never leave the execution role without pull permissions between a delete
    # and its replacement.
    create_before_destroy = true

    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Wrong AWS account: expected ${var.expected_account_id}, but the current credentials belong to ${data.aws_caller_identity.current.account_id}. Re-run with credentials for the intended account."
    }
  }

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ECRAuthorizationToken"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*"
      },
      {
        Sid    = "PullSharedRepository"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer"
        ]
        Resource = var.shared_ecr_repository_arn
      }
    ]
  })
}
