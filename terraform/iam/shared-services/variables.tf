variable "aws_region" { type = string }
variable "expected_account_id" {
  type        = string
  description = "Shared Services AWS account ID. Prevents applying with credentials for the wrong account."
}
variable "gitlab_project_path" { type = string }
variable "ecr_repository_name" { type = string }
