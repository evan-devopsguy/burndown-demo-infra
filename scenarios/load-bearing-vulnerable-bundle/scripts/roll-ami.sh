#!/usr/bin/env bash
# Roll the fleet to a new AMI the way a real image pipeline does it:
# flip the SSM pointer, start an instance refresh. Terraform is not involved
# and never notices — the launch template resolves the pointer at launch.
#
#   ./roll-ami.sh <ami-id>
#
# Point it at the bundle_mode=deleted AMI for the on-camera failure roll,
# and at bundle_mode=surgical for the fix roll.
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""

AMI_ID="${1:?usage: ./roll-ami.sh <ami-id>}"

PARAM="$(terraform output -raw ami_parameter_name)"
ASG="$(terraform output -raw asg_name)"

echo "==> pointing ${PARAM} at ${AMI_ID}"
# --data-type must be restated on every overwrite or SSM downgrades the
# parameter to plain text and launch templates refuse to resolve it.
aws ssm put-parameter --name "$PARAM" --value "$AMI_ID" --type String \
  --data-type "aws:ec2:image" --overwrite >/dev/null

# A still-settling refresh from a previous roll blocks the new one — cancel
# it and wait; the instances it already launched are unaffected.
ACTIVE="$(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG" \
  --query 'InstanceRefreshes[?Status==`InProgress`||Status==`Pending`] | length(@)' --output text)"
if [[ "$ACTIVE" != "0" ]]; then
  echo "==> cancelling the previous instance refresh"
  aws autoscaling cancel-instance-refresh --auto-scaling-group-name "$ASG" >/dev/null
  until [[ "$(aws autoscaling describe-instance-refreshes --auto-scaling-group-name "$ASG" \
    --query 'InstanceRefreshes[?Status==`InProgress`||Status==`Pending`||Status==`Cancelling`] | length(@)' --output text)" == "0" ]]; do
    sleep 5
  done
fi

echo "==> starting instance refresh on ${ASG}"
aws autoscaling start-instance-refresh \
  --auto-scaling-group-name "$ASG" \
  --preferences '{"MinHealthyPercentage": 50, "InstanceWarmup": 60}' \
  --query 'InstanceRefreshId' --output text

echo "==> rolling. Watch with:  ./scripts/watch-replace-loop.sh"
