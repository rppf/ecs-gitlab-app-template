variable "aws_region" { type = string }
variable "expected_account_id" {
  type        = string
  description = "AWS account ID that owns the shared ECR repository. Prevents applying with credentials for the wrong account."
}
variable "ecr_repository_name" { type = string }
variable "allowed_execution_role_arns" {
  type        = list(string)
  description = "All Development and Production ECS task execution role ARNs for all approved applications."

  validation {
    condition     = length(var.allowed_execution_role_arns) > 0
    error_message = "Provide at least one ECS task execution role ARN. An empty principal list is not a valid repository policy and would remove every application's pull access."
  }
}
