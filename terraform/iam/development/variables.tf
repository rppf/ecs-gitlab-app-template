variable "aws_region" { type = string }
variable "expected_account_id" {
  type        = string
  description = "AWS account ID this root must be applied against. Prevents applying with credentials for the wrong account."
}
variable "gitlab_project_path" { type = string }
variable "ecs_cluster_arn" { type = string }
variable "task_definition_families" {
  type        = list(string)
  description = "ECS task definition families this pipeline may describe. Keep in sync with task_family in deployment/config/*.json."
}
variable "ecs_service_arns" {
  type        = list(string)
  description = "Only the ECS services this GitLab project may update in this account."
}
variable "task_and_execution_role_arns" {
  type        = list(string)
  description = "Exact ECS task role and execution role ARNs this pipeline may pass to ecs-tasks.amazonaws.com."
}
variable "ecs_task_execution_role_name" {
  type        = string
  description = "Name of the existing ECS task execution role to receive cross-account ECR pull permissions."
}
variable "shared_ecr_repository_arn" { type = string }
