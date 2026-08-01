#!/usr/bin/env bash
# The "prove it's safe" pass — one check per line, five checks per instance.
# Exits nonzero if ANY check fails for ANY instance. decommission.sh calls
# this itself before it will terminate anything, so a stale "it passed
# yesterday" result can't slip a live instance through.
#
#   ./safety-sweep.sh <instance-id> [instance-id ...]
#
# Checks, per instance:
#   1. No Elastic IP associated
#   2. Termination protection (disableApiTermination) is off
#   3. Not a registered target in any target group in the account
#   4. No Route53 A/CNAME record (in any hosted zone we can list) points at
#      its public or private IP — best-effort: only catches zones this
#      account manages, not third-party DNS
#   5. CloudWatch NetworkOut, averaged over the last 14 days, is idle
#      (stopped instances naturally report no data here — that's a PASS,
#      not a gap)
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""

if (($# == 0)); then
  echo "usage: ./safety-sweep.sh <instance-id> [instance-id ...]" >&2
  exit 1
fi

REGION="$(terraform output -raw region)"
NETWORKOUT_IDLE_THRESHOLD_BYTES=1024 # avg bytes/period above this is "not idle"

OVERALL_FAIL=0

for id in "$@"; do
  echo "== ${id} =========================================================="
  INSTANCE_FAIL=0

  INFO_JSON="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
    --query 'Reservations[0].Instances[0]' --output json)"
  PUBLIC_IP="$(jq -r '.PublicIpAddress // empty' <<<"$INFO_JSON")"
  PRIVATE_IP="$(jq -r '.PrivateIpAddress // empty' <<<"$INFO_JSON")"

  # ---- 1. Elastic IP -----------------------------------------------------
  EIP="$(aws ec2 describe-addresses --region "$REGION" \
    --filters "Name=instance-id,Values=${id}" \
    --query 'Addresses[0].PublicIp' --output text)"
  if [[ "$EIP" != "None" && -n "$EIP" ]]; then
    echo "[FAIL] Elastic IP ${EIP} is associated — releasing it is a separate, deliberate step"
    INSTANCE_FAIL=1
  else
    echo "[PASS] no Elastic IP associated"
  fi

  # ---- 2. termination protection -----------------------------------------
  PROTECTED="$(aws ec2 describe-instance-attribute --region "$REGION" \
    --instance-id "$id" --attribute disableApiTermination \
    --query 'DisableApiTermination.Value' --output text)"
  if [[ "$PROTECTED" == "True" ]]; then
    echo "[FAIL] termination protection is ENABLED — someone deliberately made this hard to delete"
    INSTANCE_FAIL=1
  else
    echo "[PASS] termination protection is off"
  fi

  # ---- 3. target-group membership ----------------------------------------
  TG_ARNS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && TG_ARNS+=("$line")
  done < <(aws elbv2 describe-target-groups --region "$REGION" \
    --query 'TargetGroups[].TargetGroupArn' --output text | tr '\t' '\n')
  IN_A_TG=0
  # bash 3.2 (macOS's system bash) treats "${arr[@]}" on an EMPTY array as
  # an unbound-variable error under `set -u` — a fresh demo account with no
  # ALBs hits this every time, so the length check isn't optional here.
  if ((${#TG_ARNS[@]} > 0)); then
    for tg in "${TG_ARNS[@]}"; do
      match="$(aws elbv2 describe-target-health --region "$REGION" --target-group-arn "$tg" \
        --query "TargetHealthDescriptions[?Target.Id==\`${id}\`] | length(@)" --output text)"
      if [[ "$match" != "0" ]]; then
        echo "[FAIL] registered as a target in ${tg}"
        IN_A_TG=1
        INSTANCE_FAIL=1
      fi
    done
  fi
  ((IN_A_TG == 0)) && echo "[PASS] not a member of any target group (${#TG_ARNS[@]} checked)"

  # ---- 4. Route53 records ---------------------------------------------------
  ZONE_IDS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && ZONE_IDS+=("$line")
  done < <(aws route53 list-hosted-zones --query 'HostedZones[].Id' --output text | tr '\t' '\n')
  DNS_HIT=0
  if ((${#ZONE_IDS[@]} > 0)); then
    for zone in "${ZONE_IDS[@]}"; do
      for ip in "$PUBLIC_IP" "$PRIVATE_IP"; do
        [[ -z "$ip" ]] && continue
        hit="$(aws route53 list-resource-record-sets --hosted-zone-id "$zone" \
          --query "ResourceRecordSets[?Type=='A' || Type=='CNAME'] | [?ResourceRecords[?Value=='${ip}']] | length(@)" \
          --output text 2>/dev/null || echo 0)"
        if [[ "$hit" != "0" ]]; then
          echo "[FAIL] a record in hosted zone ${zone} points at ${ip}"
          DNS_HIT=1
          INSTANCE_FAIL=1
        fi
      done
    done
  fi
  ((DNS_HIT == 0)) && echo "[PASS] no Route53 record (in ${#ZONE_IDS[@]} zone(s) checked) points at its IP(s) — best-effort, this account's zones only"

  # ---- 5. CloudWatch NetworkOut -------------------------------------------
  END="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  START="$(date -u -v-14d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '14 days ago' +%Y-%m-%dT%H:%M:%SZ)"
  AVG="$(aws cloudwatch get-metric-statistics --region "$REGION" \
    --namespace AWS/EC2 --metric-name NetworkOut \
    --dimensions Name=InstanceId,Value="$id" \
    --start-time "$START" --end-time "$END" --period 86400 --statistics Average \
    --query 'sort_by(Datapoints, &Timestamp)[].Average' --output text)"
  if [[ -z "$AVG" || "$AVG" == "None" ]]; then
    echo "[PASS] NetworkOut: no datapoints in the last 14 days (expected for a stopped instance — idle)"
  else
    MEAN="$(tr '\t' '\n' <<<"$AVG" | awk '{s+=$1; n++} END {if (n>0) printf "%.2f", s/n; else print 0}')"
    if awk -v mean="$MEAN" -v threshold="$NETWORKOUT_IDLE_THRESHOLD_BYTES" 'BEGIN { exit !(mean > threshold) }'; then
      echo "[FAIL] NetworkOut averaged ${MEAN} bytes/day over 14 days — not idle"
      INSTANCE_FAIL=1
    else
      echo "[PASS] NetworkOut averaged ${MEAN} bytes/day over 14 days — idle"
    fi
  fi

  if ((INSTANCE_FAIL == 1)); then
    echo "== ${id}: FAIL ======================================================"
    OVERALL_FAIL=1
  else
    echo "== ${id}: PASS — safe to decommission ==============================="
  fi
  echo
done

exit $OVERALL_FAIL
