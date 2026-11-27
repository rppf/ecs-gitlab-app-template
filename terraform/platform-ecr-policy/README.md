# Centrally owned shared ECR repository policy

Copy this directory into a dedicated platform/infrastructure GitLab repository and maintain exactly one Terraform state for the shared ECR repository policy. Do not apply this root separately from each application repository: `aws_ecr_repository_policy` manages the complete repository policy, so per-application applies could overwrite other applications' allowed task execution role principals.

Add every approved Development and Production ECS **task execution role ARN** to `allowed_execution_role_arns`. The consuming accounts must also attach the identity policy that grants `ecr:GetAuthorizationToken` and the repository pull actions to each task execution role. The application repository's `terraform/iam/development` and `production` roots add that identity policy to the existing roles.

Inspect and merge any existing ECR repository policy statements before the first apply. This resource owns the entire repository policy document.
