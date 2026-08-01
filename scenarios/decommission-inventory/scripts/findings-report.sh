#!/usr/bin/env bash
# Real scanner counts, no fabrication: scan every non-terminated instance's
# root volume with trivy's VM image scanner and print CRITICAL/HIGH counts
# per instance + a total. Run it before and after ./scripts/decommission.sh
# to show the cliff.
#
#   ./findings-report.sh
#
# Written and verified against trivy 0.72.0 (`trivy vm --help`); pin this
# version if you install fresh for the shoot, since `trivy vm` is still
# EXPERIMENTAL upstream and its flags can move between releases.
#
# WHY WE DON'T SCAN THE AMI DIRECTLY:
# `trivy vm ami:<id>` reads the AMI's backing snapshot via the EBS direct
# APIs, which explicitly refuse public/marketplace snapshots — see
# https://trivy.dev/docs/latest/target/vm/. Every orphan in this scenario
# boots from a public Canonical/Amazon base image, so `trivy vm ami:...`
# on any of them fails outright.
#
# The fallback: once an instance is running from that public AMI, its
# attached root VOLUME is account-owned, even though the AMI it booted from
# isn't. Snapshotting that volume produces an account-owned, non-public
# snapshot, which the EBS direct APIs are happy to serve — so we scan
# `ebs:<our-own-snapshot>` instead of `ami:<public-ami>`. Same bits, no
# public-snapshot restriction.
#
# LIVE-VERIFICATION TODO: confirm the calling identity has
# ec2:CreateSnapshot / DescribeSnapshots / DeleteSnapshot / DescribeVolumes
# / DescribeInstances / DescribeImages, AND the EBS direct API permissions
# ebs:ListSnapshotBlocks + ebs:GetSnapshotBlock (these are separate from the
# usual ec2:* actions and are easy to miss in a scoped-down demo-account
# policy). Confirmed to be needed per trivy's own docs; not yet exercised
# against a real snapshot in this account.
set -euo pipefail
cd "$(dirname "$0")/.."
export AWS_PAGER=""

REGION="$(terraform output -raw region)"
WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

command -v trivy >/dev/null || { echo "trivy not found on PATH — brew install trivy" >&2; exit 1; }

INSTANCE_IDS=()
while IFS= read -r line; do
  [[ -n "$line" ]] && INSTANCE_IDS+=("$line")
done < <(aws ec2 describe-instances --region "$REGION" \
  --filters "Name=instance-state-name,Values=running,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text | tr '\t' '\n')

if ((${#INSTANCE_IDS[@]} == 0)); then
  echo "no running/stopped instances found in ${REGION}"
  exit 0
fi

echo "==> scanning ${#INSTANCE_IDS[@]} instance(s): ${INSTANCE_IDS[*]}"

# ---- phase 1: kick off every snapshot up front, don't wait serially -----
# Seven sequential `wait snapshot-completed` calls is minutes of dead air on
# camera. Start them all, then wait on the batch.
#
# Parallel arrays, not an associative array (declare -A is bash 4+; this
# repo is used from macOS, which ships bash 3.2) — NAMES[i]/SNAP_IDS[i]
# describe INSTANCE_IDS[i].
NAMES=()
SNAP_IDS=()
for id in "${INSTANCE_IDS[@]}"; do
  # shellcheck disable=SC2016 # backtick here is a JMESPath literal, not a subshell
  name="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].Tags[?Key==`Name`].Value | [0]' --output text)"
  [[ "$name" == "None" || -z "$name" ]] && name="-"
  NAMES+=("$name")

  vol_id="$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].Ebs.VolumeId' --output text)"

  snap_id="$(aws ec2 create-snapshot --region "$REGION" --volume-id "$vol_id" \
    --description "findings-report scan of ${id}" \
    --tag-specifications 'ResourceType=snapshot,Tags=[{Key=DemoScenario,Value=decommission-inventory},{Key=Purpose,Value=findings-scan-temp}]' \
    --query 'SnapshotId' --output text)"
  echo "    ${id} (${name}) volume ${vol_id} -> snapshot ${snap_id} (in progress)"
  SNAP_IDS+=("$snap_id")
done

echo "==> waiting for ${#SNAP_IDS[@]} snapshot(s) to complete"
aws ec2 wait snapshot-completed --region "$REGION" --snapshot-ids "${SNAP_IDS[@]}"

# ---- phase 2: scan each snapshot, tally severities ------------------------
printf '%-20s %-20s %-10s %-8s %-8s\n' "INSTANCE" "NAME" "SNAPSHOT" "CRITICAL" "HIGH"
printf '%s\n' "------------------------------------------------------------------------"

TOTAL_CRIT=0
TOTAL_HIGH=0
i=0
while ((i < ${#INSTANCE_IDS[@]})); do
  id="${INSTANCE_IDS[$i]}"
  name="${NAMES[$i]}"
  snap_id="${SNAP_IDS[$i]}"
  out_file="${WORKDIR}/${snap_id}.json"

  trivy vm --scanners vuln --aws-region "$REGION" --format json --quiet \
    -o "$out_file" "ebs:${snap_id}"

  crit="$(jq '[.Results[]?.Vulnerabilities[]? | select(.Severity=="CRITICAL")] | length' "$out_file")"
  high="$(jq '[.Results[]?.Vulnerabilities[]? | select(.Severity=="HIGH")] | length' "$out_file")"

  printf '%-20s %-20s %-10s %-8s %-8s\n' "$id" "$name" "$snap_id" "$crit" "$high"

  TOTAL_CRIT=$((TOTAL_CRIT + crit))
  TOTAL_HIGH=$((TOTAL_HIGH + high))
  i=$((i + 1))
done

printf '%s\n' "------------------------------------------------------------------------"
printf '%-20s %-20s %-10s %-8s %-8s\n' "TOTAL" "" "" "$TOTAL_CRIT" "$TOTAL_HIGH"

echo
echo "==> cleaning up ${#SNAP_IDS[@]} scan-temp snapshot(s)"
for snap_id in "${SNAP_IDS[@]}"; do
  aws ec2 delete-snapshot --region "$REGION" --snapshot-id "$snap_id" || true
done
