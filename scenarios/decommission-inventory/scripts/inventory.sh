#!/usr/bin/env bash
# The identification pass: every EC2 instance in the account/region, whether
# or not it belongs to this scenario. That's deliberate — the whole point of
# an inventory sweep is that you don't get to filter by "things I already
# know about." Terminated instances are excluded; everything else is listed.
#
#   ./inventory.sh
#
# Columns: instance id, Name tag (or "-"), state, launch time, AMI id + AMI
# creation date (or "(deregistered)" if the AMI no longer exists — itself an
# archaeology beat), and the tags that matter for triage. An instance with
# no Name, Project, or Owner tag is flagged UNTAGGED regardless of whether it
# carries other tags (e.g. DemoScenario) — "untagged" means nobody can tell
# who owns it at a glance, not "zero tags of any kind."
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""

REGION="$(terraform output -raw region)"

INSTANCES_JSON="$(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].{Id:InstanceId,State:State.Name,Launch:LaunchTime,Ami:ImageId,Tags:Tags}' \
  --output json)"

COUNT="$(echo "$INSTANCES_JSON" | jq 'length')"
if [[ "$COUNT" -eq 0 ]]; then
  echo "no instances found in ${REGION}"
  exit 0
fi

# Batch-resolve AMI creation dates once instead of per-instance. Some AMIs
# may have been deregistered since the instance launched — that's expected
# for this scenario's years-old orphans and is worth surfacing, not hiding.
#
# Parallel arrays, not an associative array (declare -A is bash 4+; this
# repo is used from macOS, which ships bash 3.2) — AMI_DATES[i]/AMI_NAMES[i]
# describe AMI_IDS[i]. ami_index looks up the array position for an id.
AMI_IDS=()
while IFS= read -r line; do
  [[ -n "$line" ]] && AMI_IDS+=("$line")
done < <(echo "$INSTANCES_JSON" | jq -r '[.[].Ami] | unique[]')

AMI_DATES=()
AMI_NAMES=()
for ami in "${AMI_IDS[@]}"; do
  info="$(aws ec2 describe-images --region "$REGION" --image-ids "$ami" \
    --query 'Images[0].[CreationDate,Name]' --output text 2>/dev/null || true)"
  if [[ -z "$info" || "$info" == "None"* ]]; then
    AMI_DATES+=("(deregistered)")
    AMI_NAMES+=("(deregistered)")
  else
    AMI_DATES+=("$(cut -f1 <<<"$info")")
    AMI_NAMES+=("$(cut -f2 <<<"$info")")
  fi
done

ami_index() {
  local target="$1" i=0
  while ((i < ${#AMI_IDS[@]})); do
    [[ "${AMI_IDS[$i]}" == "$target" ]] && { echo "$i"; return; }
    i=$((i + 1))
  done
  echo "-1"
}

printf '%-20s %-20s %-10s %-22s %-14s %-24s %s\n' \
  "INSTANCE" "NAME" "STATE" "LAUNCHED" "AMI" "AMI CREATED" "TAGS"
printf '%s\n' "-------------------------------------------------------------------------------------------------------------------------------------"

echo "$INSTANCES_JSON" | jq -c '.[]' | while read -r row; do
  id="$(jq -r '.Id' <<<"$row")"
  state="$(jq -r '.State' <<<"$row")"
  launch="$(jq -r '.Launch' <<<"$row")"
  ami="$(jq -r '.Ami' <<<"$row")"
  name="$(jq -r '(.Tags // []) | map(select(.Key=="Name")) | .[0].Value // "-"' <<<"$row")"
  has_owner_tag="$(jq -r '(.Tags // []) | map(.Key) | any(. == "Name" or . == "Project" or . == "Owner")' <<<"$row")"
  tags="$(jq -r '(.Tags // []) | map("\(.Key)=\(.Value)") | join(",")' <<<"$row")"
  [[ -z "$tags" ]] && tags="(none)"

  label="$name"
  if [[ "$has_owner_tag" == "false" ]]; then
    label="-- UNTAGGED --"
  fi

  idx="$(ami_index "$ami")"
  if [[ "$idx" == "-1" ]]; then
    ami_date="?"
  else
    ami_date="${AMI_DATES[$idx]}"
  fi

  printf '%-20s %-20s %-10s %-22s %-14s %-24s %s\n' \
    "$id" "$label" "$state" "$launch" "$ami" "$ami_date" "$tags"
done

echo
echo "-- AMI names (for reference) --------------------------------------------------------------"
i=0
while ((i < ${#AMI_IDS[@]})); do
  printf '%-14s %s\n' "${AMI_IDS[$i]}" "${AMI_NAMES[$i]}"
  i=$((i + 1))
done
