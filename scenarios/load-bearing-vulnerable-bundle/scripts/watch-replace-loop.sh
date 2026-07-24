#!/usr/bin/env bash
# The money shot: live target health + ASG activity, refreshed every 10 s.
# Healthy roll: instances go initial -> healthy and stay. Broken roll:
# unhealthy -> terminate -> launch -> unhealthy, forever — the replace loop.
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""

TG_ARN="$(terraform output -raw target_group_arn)"
ASG="$(terraform output -raw asg_name)"

while true; do
  clear
  date -u '+== %Y-%m-%dT%H:%M:%SZ ======================================'

  echo
  echo '-- target health ------------------------------------------------'
  aws elbv2 describe-target-health --target-group-arn "$TG_ARN" \
    --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' \
    --output table

  echo
  echo '-- last 6 scaling activities -------------------------------------'
  aws autoscaling describe-scaling-activities --auto-scaling-group-name "$ASG" \
    --max-items 6 \
    --query 'Activities[].[StartTime,StatusCode,Description]' --output table

  sleep 10
done
