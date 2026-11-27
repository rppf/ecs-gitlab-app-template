#!/usr/bin/env bash
set -Eeuo pipefail

: "${APP_NAME:?APP_NAME is required}"
: "${ECR_ACCOUNT_ID:?ECR_ACCOUNT_ID is required}"
: "${ECR_REGION:?ECR_REGION is required}"
: "${ECR_REPOSITORY:?ECR_REPOSITORY is required}"
: "${CI_COMMIT_SHA:?CI_COMMIT_SHA is required}"
: "${CI_PIPELINE_IID:?CI_PIPELINE_IID is required}"
: "${CI_JOB_ID:?CI_JOB_ID is required}"

if [[ ! "$APP_NAME" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
  echo "APP_NAME must be lowercase and contain only a-z, 0-9, dot, underscore, or hyphen." >&2
  exit 1
fi
if [[ ! "$ECR_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
  echo "ECR_ACCOUNT_ID must be a 12-digit AWS account ID." >&2
  exit 1
fi

ECR_REGISTRY="${ECR_ACCOUNT_ID}.dkr.ecr.${ECR_REGION}.amazonaws.com"
# CI_JOB_ID is unique per job execution. A retried build keeps the same commit
# and pipeline IID, so without it the tag would collide with the image an
# immutable ECR repository already accepted.
IMAGE_TAG="${APP_NAME}-${CI_COMMIT_SHA:0:12}-${CI_PIPELINE_IID}-${CI_JOB_ID}"
if (( ${#IMAGE_TAG} > 128 )); then
  echo "Generated ECR image tag is longer than 128 characters: $IMAGE_TAG" >&2
  exit 1
fi
IMAGE_URI="${ECR_REGISTRY}/${ECR_REPOSITORY}:${IMAGE_TAG}"

aws ecr get-login-password --region "$ECR_REGION" |
  docker login --username AWS --password-stdin "$ECR_REGISTRY"

echo "Building ${IMAGE_URI}"
docker build --pull --tag "$IMAGE_URI" .
docker push "$IMAGE_URI"

# Dotenv artifact consumed by the Development deployment job.
printf 'IMAGE_TAG=%s\nIMAGE_URI=%s\n' "$IMAGE_TAG" "$IMAGE_URI" > build.env

echo "Pushed image: ${IMAGE_URI}"
