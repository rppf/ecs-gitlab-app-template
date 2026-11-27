#!/usr/bin/env bash
set -Eeuo pipefail

ENVIRONMENT="${1:?Usage: rollback-ecs.sh <dev|prod> <service-key> <task-definition-arn>}"
SERVICE_KEY="${2:?Usage: rollback-ecs.sh <dev|prod> <service-key> <task-definition-arn>}"
TARGET_TASK_DEF="${3:?Usage: rollback-ecs.sh <dev|prod> <service-key> <task-definition-arn>}"

case "$ENVIRONMENT" in dev|prod) ;; *) echo "Environment must be dev or prod" >&2; exit 2 ;; esac
CONFIG="deployment/config/${ENVIRONMENT}.json"
[[ -f "$CONFIG" ]] || { echo "Missing config: $CONFIG" >&2; exit 1; }

ACCOUNT_ID=$(jq -r '.account_id' "$CONFIG")
REGION=$(jq -r '.aws_region' "$CONFIG")
CLUSTER=$(jq -r '.cluster' "$CONFIG")
SERVICE=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].service // empty' "$CONFIG")
FAMILY=$(jq -r --arg key "$SERVICE_KEY" '.services[$key].task_family // empty' "$CONFIG")

[[ -n "$SERVICE" && -n "$FAMILY" ]] || { echo "Unknown service key: $SERVICE_KEY" >&2; exit 1; }
export AWS_DEFAULT_REGION="$REGION"
ACTUAL_ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
[[ "$ACTUAL_ACCOUNT" == "$ACCOUNT_ID" ]] || { echo "Wrong AWS account credentials" >&2; exit 1; }

TARGET_FAMILY=$(aws ecs describe-task-definition \
  --task-definition "$TARGET_TASK_DEF" \
  --query 'taskDefinition.family' --output text)
[[ "$TARGET_FAMILY" == "$FAMILY" ]] || {
  echo "Task definition family ${TARGET_FAMILY} does not match expected ${FAMILY}" >&2
  exit 1
}

aws ecs update-service \
  --cluster "$CLUSTER" \
  --service "$SERVICE" \
  --task-definition "$TARGET_TASK_DEF" >/dev/null

aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICE"
ACTIVE=$(aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICE" \
  --query 'services[0].taskDefinition' --output text)
[[ "$ACTIVE" == "$TARGET_TASK_DEF" ]] || { echo "Rollback verification failed: ${ACTIVE}" >&2; exit 1; }
echo "Rollback successful: ${ACTIVE}"
