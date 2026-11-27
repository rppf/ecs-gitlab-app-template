#!/usr/bin/env bash
# Source this file: source deployment/scripts/assume-role.sh "$ROLE_ARN"
set -Eeuo pipefail

ROLE_ARN="${1:?Usage: source assume-role.sh <role-arn>}"
: "${AWS_ID_TOKEN:?GitLab OIDC token AWS_ID_TOKEN is not set}"
: "${CI_PIPELINE_ID:?CI_PIPELINE_ID is not set}"

SESSION_NAME="gitlab-${CI_PROJECT_ID:-project}-${CI_PIPELINE_ID}"

# Capture the STS response explicitly: a failing command inside process
# substitution would not propagate its exit status through `read`.
if ! STS_OUTPUT=$(aws sts assume-role-with-web-identity \
  --role-arn "$ROLE_ARN" \
  --role-session-name "$SESSION_NAME" \
  --web-identity-token "$AWS_ID_TOKEN" \
  --duration-seconds 3600 \
  --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' \
  --output text); then
  echo "Could not assume ${ROLE_ARN} with the GitLab OIDC token." >&2
  return 1 2>/dev/null || exit 1
fi

read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN <<< "$STS_OUTPUT"

if [[ -z "${AWS_ACCESS_KEY_ID:-}" || -z "${AWS_SECRET_ACCESS_KEY:-}" || -z "${AWS_SESSION_TOKEN:-}" ]]; then
  echo "STS returned incomplete credentials for ${ROLE_ARN}." >&2
  return 1 2>/dev/null || exit 1
fi

export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
unset AWS_PROFILE
aws sts get-caller-identity --output json
