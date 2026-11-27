# ECS Fargate + GitLab CI/CD application template

This repository is a starter template for **one application**. It builds an immutable image, pushes it to one shared ECR repository in a Shared Services AWS account, deploys to a separate Development AWS account, and promotes the same image tag to a separate Production AWS account.

## Target account model

| Account | Responsibility |
|---|---|
| Shared Services | Existing shared ECR repository and one GitLab publisher role per application project |
| Development | Development ECS cluster/services, deployment role, Fargate task execution roles |
| Production | Production ECS cluster/services, deployment role, Fargate task execution roles |

This template assumes GitLab.com, ECS rolling deployments (`deploymentController.type = ECS`, strategy `ROLLING`), a Dockerfile in the repository root, and a GitLab Runner that supports Docker-in-Docker in privileged mode. It does not provision or change existing ECS clusters, services, networking, load balancers, or task roles.

## 1. Customize this repository first

1. Rename this repository or copy the template into the actual application's GitLab repository.
2. Set `APP_NAME` as a project CI/CD variable and use a lowercase image name (for example `orders-api`). The default in `.gitlab-ci.yml` is intentionally empty so a missing value fails the build instead of pushing to a `replace-me` namespace.
3. Edit `deployment/config/dev.json` and `deployment/config/prod.json` with real account IDs, regions, cluster names, ECS service names, task role ARNs, and task-definition file paths.
4. Copy/rename `deployment/task-definitions/api.json.example` to the path configured in both environment files. Export the current running task definition from both environments and reconcile differences before using it. Do not deploy the simplified example without adapting it to the real application. The `test` CI job fails until every configured task-definition file exists and contains the configured `container_name`, so a missing template is caught before the deploy stage.
5. Add the application's real `Dockerfile` and tests. Replace the placeholder `test` job in `.gitlab-ci.yml` with actual test commands.
6. Add all required container settings to the task-definition template: logging, secrets references, environment variables, ports, health checks, volumes, runtime platform, and any sidecars.

The task-definition template deliberately contains placeholders for image, task role, and execution role. The deployment script injects the values for the selected environment at deploy time.

## 2. Bootstrap AWS prerequisites

In **each of the three AWS accounts**, create or reuse the GitLab OIDC provider:

- Issuer/provider URL: `https://gitlab.com`
- Audience/client ID: `sts.amazonaws.com`

The Terraform roots use a data source to look up an existing provider. If the provider does not exist, create it once in that account before running Terraform. Do not create duplicate providers.

The shared ECR repository policy is platform-level, not application-level. The sample under `terraform/platform-ecr-policy` must be moved to a dedicated platform/infrastructure GitLab repository and applied once from a single state. Do not apply a copy from every application repo: one app's apply could remove another app's Fargate pull permissions. Merge existing repository policy statements before the first central apply.

The ECR repository is read through a Terraform data source. This template does not create or take ownership of the existing repository. Enable tag immutability on that repository separately after checking the impact on other publishers. Use a unique tag for every pipeline run. The central repository policy is maintained separately in `terraform/platform-ecr-policy` and must have one central owner/state.

## 3. Terraform IAM setup

Run each root from its own directory using AWS credentials for the matching account. Each root requires an `expected_account_id` variable and refuses to create roles or policies when the current credentials belong to a different account. Use a separate S3 state bucket per account (or a centrally governed state account with explicit access) and a unique key per root. The supplied `backend.tf.example` is a backend block only; rename it to `backend.tf` and pass your real backend settings during `terraform init`. This template requires Terraform 1.10+ so the S3 backend can use native lockfiles. The AWS provider is pinned to `~> 6.0`; commit the generated `.terraform.lock.hcl` for each root so later runs cannot silently jump provider versions. Do not commit state files or `terraform.tfvars`.

Example for Shared Services (replace the bucket and state region; use different buckets for Development and Production if that is your account policy):

```bash
cd terraform/iam/shared-services
cp backend.tf.example backend.tf
terraform init \
  -backend-config="bucket=<SHARED_SERVICES_TERRAFORM_STATE_BUCKET>" \
  -backend-config="key=ecs-cicd-iam/shared-services/terraform.tfstate" \
  -backend-config="region=<STATE_BUCKET_REGION>" \
  -backend-config="encrypt=true" \
  -backend-config="use_lockfile=true"
```

Use keys ending in `development/terraform.tfstate` and `production/terraform.tfstate` for the other roots. Make sure the identity used by Terraform can access the relevant bucket and lockfile objects.

### Shared Services account

```bash
cd terraform/iam/shared-services
cp terraform.tfvars.example terraform.tfvars
# Edit the GitLab project path, ECR repository name, and region.
terraform init
terraform fmt -recursive
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

### Development account

```bash
cd terraform/iam/development
cp terraform.tfvars.example terraform.tfvars
# Edit account/cluster/service/task-role values and ECR repository ARN.
terraform init
terraform fmt -recursive
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```

### Production account

Repeat using `terraform/iam/production` and Production account values.

The Development and Production roots attach an ECR pull policy to an **existing** ECS task execution role by role name. They do not create or replace that role. Confirm the role trust policy allows `ecs-tasks.amazonaws.com` and retain any existing permissions needed for CloudWatch Logs, Secrets Manager, or SSM Parameter Store. Role names include a shortened sanitized GitLab project path so separate application repositories do not collide in the same AWS account. The inline pull policy name also includes a project hash (`PullFromSharedECR-<hash>`), so several application repositories can share one execution role without overwriting each other's policy; it uses `create_before_destroy` so a rename never leaves the role without pull access. Set `task_definition_families` to the same families used as `task_family` in `deployment/config/*.json`: `ecs:DescribeTaskDefinition` is scoped to those families.

### Central ECR repository policy (separate platform repository)

Copy `terraform/platform-ecr-policy` into a dedicated platform/infrastructure GitLab repository and apply it once. Add every approved app's Development and Production task execution role ARN to `allowed_execution_role_arns` (at least one entry is required). Keep a single Terraform state as the owner of the shared repository policy. Do not duplicate this root in individual application repos. The policy resource sets `prevent_destroy = true`, because destroying it would remove every application's pull permission at once; remove that guard deliberately if you ever decommission the repository.

## 4. GitLab CI/CD variables

Configure these as project CI/CD variables. AWS role ARNs are identifiers, not secret access keys; they can be masked/protected according to your GitLab policy.

| Variable | Example / purpose |
|---|---|
| `APP_NAME` | **Required, no default.** `orders-api` (must be lowercase and unique in the shared repository) |
| `ECR_REGION` | Region of the Shared Services ECR repository |
| `ECR_ACCOUNT_ID` | Shared Services account ID |
| `ECR_REPOSITORY` | Existing shared repository name, for example `shared-applications` |
| `AWS_ROLE_ARN_ECR_PUBLISHER` | Publisher role ARN in Shared Services |
| `AWS_ROLE_ARN_ECS_DEV` | Deployment role ARN in Development |
| `AWS_ROLE_ARN_ECS_PROD` | Deployment role ARN in Production |
| `ECS_SERVICE_KEY` | Key under `services` in the JSON config, e.g. `api` |

Do not add `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY`. The pipeline uses GitLab OIDC ID tokens to obtain short-lived AWS credentials. The target ECS region for each environment comes from `aws_region` in `deployment/config/*.json`, not from a CI/CD variable; the deploy scripts also write that region into the application container's `awslogs-region`.

Protect `main`, restrict who can merge to it, and configure the GitLab `production` environment as a protected environment with approval requirements. The Development job runs only from `develop`. The Production job is a manual action on `main` and requires an `IMAGE_TAG` variable from a successful Development release.

## 5. Pipeline workflow

- Merge requests and pushes to `develop`/`main` run the `validate:terraform`, `validate:scripts`, and `test` jobs: Terraform `fmt -check`/`validate`, `shellcheck`, JSON validation, and checks that each configured task-definition file exists and contains the configured container.
- A push to `develop` additionally builds the image, pushes it to shared ECR, and deploys it to Development.
- The build job creates a unique immutable tag: `${APP_NAME}-${CI_COMMIT_SHA:0:12}-${CI_PIPELINE_IID}-${CI_JOB_ID}`.
- The build job publishes `IMAGE_TAG` and `IMAGE_URI` as a dotenv artifact for the Development job and displays the tag in the job log.
- To promote to Production, start a pipeline on `main`, provide `IMAGE_TAG` as a pipeline variable using the exact tag from the successful Development pipeline, then approve/run the manual Production job.
- Production does not build or push. It deploys the already-built image.

The tag is unique per **job execution**, not just per pipeline. Retrying a build reuses the commit SHA and pipeline IID but receives a new `CI_JOB_ID`, so the push never collides with a tag an immutable repository has already accepted. Starting a new pipeline also produces a new tag. Build and deployment jobs retry automatically only on runner/API failures, never after a failed deployment script.

## 6. Runner requirements

The sample build job uses Docker-in-Docker. The selected GitLab Runner must support privileged mode and a Docker service. If your organization does not allow privileged runners, replace the build job with an approved BuildKit, rootless Buildah, or other image-building approach.

## 7. Windows workstation scripts (PowerShell)

The repository contains **both Bash and PowerShell implementations**:

- `deployment/scripts/*.sh` stays in place and is used by the GitLab Linux runner in `.gitlab-ci.yml`.
- `deployment/scripts/powershell/*.ps1` is for running build, deploy, and rollback operations from a Windows workstation.

The GitLab pipeline is intentionally unchanged and continues to use Bash. The PowerShell scripts do not replace or remove the Bash scripts.

### Windows prerequisites

Install or obtain the organization-approved versions of:

- PowerShell 7.4 or later (`pwsh`).
- AWS CLI v2.
- Docker Desktop (or an approved Docker-compatible engine).
- Git for Windows.
- An AWS IAM Identity Center / AWS SSO profile for each account operation you are authorized to perform.

Open PowerShell 7 in the application repository root. The repository's `.gitattributes` forces LF line endings for `*.sh`, so a Windows checkout cannot break the Bash scripts used by the Linux runner. Confirm the tools are available:

```powershell
$PSVersionTable.PSVersion
aws --version
docker --version
git --version
```

### Authenticate using AWS IAM Identity Center

For local workstation use, prefer separate AWS SSO profiles for Shared Services, Development, and Production. Do not copy GitLab's OIDC job token or long-lived AWS access keys onto your laptop.

Example profile login (use the actual profile names configured by your administrator):

```powershell
aws sso login --profile shared-services-publisher
aws sso login --profile dev-operator
aws sso login --profile prod-operator
```

Select the profile for the operation you are about to run:

```powershell
$env:AWS_PROFILE = 'shared-services-publisher'
aws sts get-caller-identity
```

The output account must be the Shared Services account before running the image build/push script. Before deployment, switch to the corresponding environment profile and verify the account again. The deployment script independently checks the account ID against the selected environment JSON config.

The optional `assume-role.ps1` script can be dot-sourced when your approved workstation/SSO principal is explicitly allowed to assume a target role:

```powershell
. .\deployment\scripts\powershell\assume-role.ps1 `
  -RoleArn 'arn:aws:iam::<ACCOUNT_ID>:role/<APPROVED_OPERATOR_ROLE>'
```

The script uses a GitLab OIDC token when `AWS_ID_TOKEN` is present; otherwise it calls `sts:AssumeRole` using the current AWS CLI identity. **The GitLab deployment roles in this template are OIDC-trusted. Do not broaden their trust policy for workstation access.** Use a separate operator role and an explicit trust relationship for human access, or use an SSO profile that already has the required permissions. When using an assumed role, the script sets temporary credentials in the current PowerShell process. Clear them before switching to another profile:

```powershell
'AWS_ACCESS_KEY_ID','AWS_SECRET_ACCESS_KEY','AWS_SESSION_TOKEN' | ForEach-Object {
    $name = $_.Trim()
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}
$env:AWS_PROFILE = 'dev-operator'
```

### Build and push an image from Windows

Set the application and central ECR details. The current AWS identity must have permission to push to the shared repository:

```powershell
$env:APP_NAME = 'orders-api'
$env:ECR_ACCOUNT_ID = '<SHARED_SERVICES_ACCOUNT_ID>'
$env:ECR_REGION = 'ap-southeast-1'
$env:ECR_REPOSITORY = 'shared-applications'
$env:AWS_PROFILE = 'shared-services-publisher'

.\deployment\scripts\powershell\build-push.ps1
```

The script uses `CI_COMMIT_SHA` and `CI_PIPELINE_IID` when present. On a workstation, it derives the commit from Git and adds a UTC timestamp to make a unique tag for an immutable ECR repository. It writes `build.env` and sets `IMAGE_TAG` / `IMAGE_URI` in the current PowerShell process.

### Deploy to Development

Switch to an authorized Development SSO profile. Set the service key to a key under `services` in `deployment/config/dev.json`:

```powershell
aws sso login --profile dev-operator
$env:AWS_PROFILE = 'dev-operator'
aws sts get-caller-identity

.\deployment\scripts\powershell\deploy-ecs.ps1 `
  -Environment dev `
  -ServiceKey api `
  -ImageUri $env:IMAGE_URI
```

The script verifies the AWS account, ECS service, and rolling deployment controller; renders the task definition; registers a revision; updates the service; waits for stability; and verifies the active revision. If the requested revision does not become active, it attempts to restore the previously active revision.

### Deploy to Production

Only promote an image that has already been deployed and validated in Development. Use the exact immutable tag from `build.env` or the Development pipeline:

```powershell
aws sso login --profile prod-operator
$env:AWS_PROFILE = 'prod-operator'
aws sts get-caller-identity

$productionImageUri = '<ECR_REGISTRY>/<ECR_REPOSITORY>:<TESTED_IMAGE_TAG>'

.\deployment\scripts\powershell\deploy-ecs.ps1 `
  -Environment prod `
  -ServiceKey api `
  -ImageUri $productionImageUri
```

The script checks that the current AWS caller is in the Production account configured in `prod.json`. It does not build or push a new image.

### Manual rollback from Windows

Use the corresponding environment SSO profile and a registered task-definition ARN from that same environment:

```powershell
aws sso login --profile dev-operator
$env:AWS_PROFILE = 'dev-operator'

.\deployment\scripts\powershell\rollback-ecs.ps1 `
  -Environment dev `
  -ServiceKey api `
  -TaskDefinitionArn 'arn:aws:ecs:ap-southeast-1:<DEV_ACCOUNT_ID>:task-definition/orders-api:17'
```

The PowerShell rollback script asks you to type `ROLLBACK` before making the service update. Keep the corresponding image in ECR for as long as the task-definition revision might be needed.

### PowerShell vs GitLab execution

| Activity | Windows workstation | GitLab Linux runner |
|---|---|---|
| AWS role authentication | AWS SSO profile / approved operator role | GitLab OIDC token |
| Build and push | `build-push.ps1` | `build-push.sh` |
| ECS deployment | `deploy-ecs.ps1` | `deploy-ecs.sh` |
| Manual rollback | `rollback-ecs.ps1` | `rollback-ecs.sh` |
| CI pipeline | Not required | `.gitlab-ci.yml` |

## 8. Export the current task definitions safely

Use the existing task definition as the source of truth. For each environment, export the current revision:

```bash
aws ecs describe-task-definition \
  --task-definition <task-definition-family-or-arn> \
  --query taskDefinition > current-task-definition.json
```

Review and sanitize the result before copying it into the repository. Remove response-only fields such as `taskDefinitionArn`, `revision`, `status`, `requiresAttributes`, `compatibilities`, `registeredAt`, `registeredBy`, and `deregisteredAt`. Check that no secret values are present. Prefer Secrets Manager or SSM references rather than literal credentials. Keep the application container name consistent with `container_name` in the environment config.

## 9. Rollback

ECS deployment circuit breaker rollback is the primary automatic rollback mechanism for an ECS rolling deployment. The script also captures the prior task-definition ARN and attempts an explicit service update to that ARN if the deployment does not stabilize. Test this in Development first.

For a manual rollback, use the Production or Development deployment role as appropriate:

```bash
./deployment/scripts/rollback-ecs.sh \
  prod api \
  arn:aws:ecs:ap-southeast-1:<PROD_ACCOUNT_ID>:task-definition/orders-api:17
```

Keep old image tags in ECR for as long as you might need to roll back to the corresponding task-definition revision. A task-definition revision cannot restore an image that has been deleted.

## 10. Important operational notes

- Verify `deploymentController.type` and `deploymentConfiguration.strategy` for each ECS service before the first deployment. The scripts intentionally reject CodeDeploy/external controllers and non-rolling strategies.
- The deploy scripts abort if the task definition still contains `<PLACEHOLDER>` tokens, such as an unreplaced `<APP_NAME>` in `awslogs-group`, and they inject `awslogs-region` from the environment config for the application container.
- Configure the ECS deployment circuit breaker (`enable=true`, `rollback=true`) on each ECS service. This template does not change the existing services automatically.
- Ensure the ECS task execution role can pull from the Shared Services ECR repository. The task execution role is used for image pulls; the application task role is for AWS API calls made by application code.
- If the application has multiple ECS services, add one task-definition template and one config entry per service. Each GitLab application repository should own only its own service definitions.
- A stable ECS deployment does not prove every business function works. Add application smoke tests and CloudWatch alarm-based deployment failure detection where appropriate.
- The CI job `resource_group` serializes releases for the same environment/service within this GitLab project. It does not serialize deployments across different GitLab projects; avoid sharing one ECS service between projects.

## 11. First test

Start with one low-risk Development service. Confirm the image is pushed to the Shared Services ECR repository, Fargate can pull it, the expected task-definition revision becomes active, the service reaches steady state, and the application passes a real smoke test. Do not enable Production promotion until rollback has also been tested in Development.
