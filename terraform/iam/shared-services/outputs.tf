output "ecr_publisher_role_arn" {
  value = module.gitlab_ecr_publisher.role_arn
}

output "ecr_repository_arn" {
  value = data.aws_ecr_repository.shared.arn
}
