data "aws_ecr_repository" "shared" {
  name = var.ecr_repository_name
}

data "aws_caller_identity" "current" {}

# This root must have exactly one owner/state in a separate platform-infrastructure repo.
# Maintain the complete allow-list here; do not run a copy from every application repo.
resource "aws_ecr_repository_policy" "shared" {
  repository = var.ecr_repository_name

  lifecycle {
    # This resource owns the entire repository policy. Destroying it would detach
    # every application's Fargate pull permission at once.
    prevent_destroy = true

    precondition {
      condition     = data.aws_caller_identity.current.account_id == var.expected_account_id
      error_message = "Wrong AWS account: expected ${var.expected_account_id}, but the current credentials belong to ${data.aws_caller_identity.current.account_id}. Re-run with credentials for the account that owns the shared repository."
    }
  }

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "AllowApprovedFargateExecutionRolesToPull"
        Effect = "Allow"
        Principal = {
          AWS = var.allowed_execution_role_arns
        }
        Action = [
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer"
        ]
      }
    ]
  })
}
