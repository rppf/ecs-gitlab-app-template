# Bootstrap checklist

## Before creating Terraform resources

- [ ] Confirm which account owns the shared ECR repository (template assumes Shared Services account).
- [ ] Set `expected_account_id` in every root's `terraform.tfvars` to the account that root manages.
- [ ] Confirm the exact GitLab project path and whether the issuer is GitLab.com or self-managed.
- [ ] Confirm GitLab OIDC provider exists in Shared Services, Development, and Production accounts.
- [ ] Confirm ECR repository name, region, current repository policy, and current tag-mutability setting.
- [ ] Identify each ECS cluster ARN and ECS service ARN.
- [ ] Identify the task execution role and application task role for every task definition.
- [ ] Set `task_definition_families` in the Development and Production roots to the `task_family` values used in `deployment/config/*.json`.
- [ ] Commit each root's `.terraform.lock.hcl` after the first `terraform init`.
- [ ] Confirm ECS services use deployment controller `ECS` and deployment strategy `ROLLING`.
- [ ] Confirm Fargate can reach the ECR regional API and S3 image layers endpoints (through NAT or appropriate VPC endpoints).

## Shared Services account

- [ ] Apply `terraform/iam/shared-services` using Shared Services credentials.
- [ ] Record `ecr_publisher_role_arn` output.
- [ ] Add the Dev/Prod task execution role ARNs to the single central ECR repository policy managed by the platform-infrastructure repository.

## Development account

- [ ] Apply `terraform/iam/development` using Development credentials.
- [ ] Record `ecs_deployment_role_arn` output.
- [ ] Confirm the existing task execution role still has its original CloudWatch Logs and secret-reading policies.

## Production account

- [ ] Apply `terraform/iam/production` using Production credentials.
- [ ] Record `ecs_deployment_role_arn` output.
- [ ] Confirm the existing task execution role still has its original CloudWatch Logs and secret-reading policies.

## GitLab

- [ ] Set the project CI/CD variables documented in README, including the required `APP_NAME`.
- [ ] Protect `develop` and `main` branches.
- [ ] Protect the `production` environment and configure required approvals.
- [ ] Confirm runner supports Docker-in-Docker in privileged mode, or replace the image builder.
- [ ] Replace placeholder tests with real application tests.
- [ ] Add/validate Dockerfile and sanitized task-definition template.

## First deployment

- [ ] Deploy one low-risk Development ECS service.
- [ ] Confirm Fargate successfully pulls from cross-account ECR.
- [ ] Confirm target task-definition revision becomes active and healthy.
- [ ] Run application smoke tests.
- [ ] Test rollback in Development.
- [ ] Only then configure and test Production promotion.
