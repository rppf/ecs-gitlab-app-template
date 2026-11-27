#!/usr/bin/env bash
set -Eeuo pipefail

ENVIRONMENT="${1:?Usage: deploy-ecs.sh <dev|prod> <service-key> <image-uri>}"
SERVICE_KEY="${2:?Usage: deploy-ecs.sh <dev|prod> <service-key> <image-uri>}"
IMAGE_URI="${3:?Usage: deploy-ecs.sh <dev|prod> <service-key> <image-uri>}"

case "$ENVIRONMENT" in
  dev|prod) ;;
  *) echo "Environment must be dev or prod" >&2; exit 2 ;;
esac

if [[ ! "$IMAGE_URI" =~ ^[0-9]{12}\.dkr\.ecr\.[a-z0-9-]+\.amazonaws\.com/.+:.+$ ]]; then
  echo "Image URI does not look like an ECR image URI: $IMAGE_URI" >&2
  exit 1
fi

CONFIG="deployment/config/${ENVIRONMENT}.json"
[[ -f "$CONFIG" ]] || { echo "Missing config: $CONFIG" >&2; exit 1; }

ACCOUNT_ID=$(jq -r '.account_id' "$CONFIG")
REGION=$(jq -r '.aws_region' "$CONFIG")
CLUSTER=$(jq -r '.cluster' "$CONFIG")
SERVICE=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].service // empty' "$CONFIG")
TASK_FILE=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].task_definition // empty' "$CONFIG")
FAMILY=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].task_family // empty' "$CONFIG")
CONTAINER=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].container_name // empty' "$CONFIG")
EXEC_ROLE=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].task_execution_role_arn // empty' "$CONFIG")
TASK_ROLE=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].task_role_arn // empty' "$CONFIG")

for value in "$ACCOUNT_ID" "$REGION" "$CLUSTER" "$SERVICE" "$TASK_FILE" "$FAMILY" "$CONTAINER" "$EXEC_ROLE" "$TASK_ROLE"; do
  [[ -n "$value" && "$value" != *"<"* ]] || { echo "Unset or placeholder config value detected" >&2; exit 1; }
done
[[ -f "$TASK_FILE" ]] || { echo "Task definition template not found: $TASK_FILE" >&2; exit 1; }

export AWS_DEFAULT_REGION="$REGION"
ACTUAL_ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
[[ "$ACTUAL_ACCOUNT" == "$ACCOUNT_ID" ]] || {
  echo "Credential account ${ACTUAL_ACCOUNT} does not match config account ${ACCOUNT_ID}" >&2
  exit 1
}

# Confirm the service exists and the deployment model is ECS rolling.
SERVICE_INFO=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE")
FAILURE_COUNT=$(jq '.failures | length' <<< "$SERVICE_INFO")
[[ "$FAILURE_COUNT" == "0" ]] || { echo "ECS service lookup failed: $SERVICE" >&2; jq '.failures' <<< "$SERVICE_INFO"; exit 1; }
CONTROLLER=$(jq -r '.services[0].deploymentController.type' <<< "$SERVICE_INFO")
STRATEGY=$(jq -r '.services[0].deploymentConfiguration.strategy // "ROLLING"' <<< "$SERVICE_INFO")
[[ "$CONTROLLER" == "ECS" && "$STRATEGY" == "ROLLING" ]] || {
  echo "Unsupported deployment model: controller=${CONTROLLER}, strategy=${STRATEGY}. Expected ECS/ROLLING." >&2
  exit 1
}

PREVIOUS_TASK_DEF=$(jq -r '.services[0].taskDefinition' <<< "$SERVICE_INFO")
[[ -n "$PREVIOUS_TASK_DEF" && "$PREVIOUS_TASK_DEF" != "null" ]] || { echo "Could not read current task definition" >&2; exit 1; }

RENDERED_FILE=$(mktemp)
trap 'rm -f "$RENDERED_FILE"' EXIT

# Only replace the selected application container; sidecars retain their images.
# CloudWatch Logs must follow the environment region, not a hardcoded template value.
jq \
  --arg family "$FAMILY" \
  --arg image "$IMAGE_URI" \
  --arg container "$CONTAINER" \
  --arg execution_role "$EXEC_ROLE" \
  --arg task_role "$TASK_ROLE" \
  --arg region "$REGION" \
  '
  del(.taskDefinitionArn, .revision, .status, .requiresAttributes,
      .compatibilities, .registeredAt, .registeredBy, .deregisteredAt)
  | .family = $family
  | .executionRoleArn = $execution_role
  | .taskRoleArn = $task_role
  | if any(.containerDefinitions[]; .name == $container) then
      .containerDefinitions |= map(
        if .name == $container then
          .image = $image
          | if .logConfiguration.logDriver == "awslogs" then
              .logConfiguration.options["awslogs-region"] = $region
            else . end
        else . end
      )
    else error("Container name not found in task definition: " + $container)
    end
  ' "$TASK_FILE" > "$RENDERED_FILE"

# Placeholders such as <APP_NAME> in awslogs-group are not injected anywhere, so
# an unreplaced one would otherwise be registered silently.
if grep -Eq '<[A-Z_]+>' "$RENDERED_FILE"; then
  echo "Rendered task definition still contains unresolved placeholders:" >&2
  grep -Eo '<[A-Z_]+>' "$RENDERED_FILE" | sort -u >&2
  exit 1
fi

NEW_TASK_DEF=$(aws ecs register-task-definition \
  --cli-input-json "file://${RENDERED_FILE}" \
  --query 'taskDefinition.taskDefinitionArn' \
  --output text)

[[ -n "$NEW_TASK_DEF" && "$NEW_TASK_DEF" != "None" ]] || { echo "Task definition registration failed" >&2; exit 1; }
echo "Registered: ${NEW_TASK_DEF}"
echo "Previous:  ${PREVIOUS_TASK_DEF}"

aws ecs update-service \
  --cluster "$CLUSTER" \
  --service "$SERVICE" \
  --task-definition "$NEW_TASK_DEF" >/dev/null

if aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICE"; then
  ACTIVE_TASK_DEF=$(aws ecs describe-services \
    --cluster "$CLUSTER" --services "$SERVICE" \
    --query 'services[0].taskDefinition' --output text)

  if [[ "$ACTIVE_TASK_DEF" == "$NEW_TASK_DEF" ]]; then
    printf 'ENVIRONMENT=%s\nSERVICE_KEY=%s\nPREVIOUS_TASK_DEFINITION=%s\nDEPLOYED_TASK_DEFINITION=%s\nIMAGE_URI=%s\n' \
      "$ENVIRONMENT" "$SERVICE_KEY" "$PREVIOUS_TASK_DEF" "$NEW_TASK_DEF" "$IMAGE_URI" \
      > deployment-result.env
    echo "Deployment succeeded: ${NEW_TASK_DEF}"
    exit 0
  fi
fi

echo "Deployment did not stabilize on the requested revision. Attempting explicit rollback to ${PREVIOUS_TASK_DEF}." >&2
aws ecs update-service \
  --cluster "$CLUSTER" \
  --service "$SERVICE" \
  --task-definition "$PREVIOUS_TASK_DEF" >/dev/null

if aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICE"; then
  ACTIVE_TASK_DEF=$(aws ecs describe-services \
    --cluster "$CLUSTER" --services "$SERVICE" \
    --query 'services[0].taskDefinition' --output text)
  if [[ "$ACTIVE_TASK_DEF" == "$PREVIOUS_TASK_DEF" ]]; then
    echo "Rollback to previous task definition completed." >&2
  else
    echo "CRITICAL: service stabilized on unexpected task definition ${ACTIVE_TASK_DEF}" >&2
  fi
else
  echo "CRITICAL: service did not stabilize after rollback attempt." >&2
fi
exit 1
