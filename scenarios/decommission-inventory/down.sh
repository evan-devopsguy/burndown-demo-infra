#!/usr/bin/env bash
# Tear the scenario down completely — Terraform's half AND the out-of-band
# half. Order matters: the orphans (and anything decommission.sh created)
# sit in the same VPC/subnet/security-group Terraform owns, so they have to
# be gone before `terraform destroy` can remove the networking underneath
# them, or destroy fails with DependencyViolation.
#
# This script does not trust any local state (log files, markers) to know
# what to clean up — it re-derives everything from the DemoScenario tag, so
# it works even if decommission.sh was only run on some orphans, was not
# run at all, or findings-report.sh left a scan-temp snapshot behind
# because it was interrupted mid-run.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PAGER=""

REGION="$(terraform output -raw region 2>/dev/null || true)"
if [[ -z "$REGION" ]]; then
  echo "==> no Terraform state / no region output — assuming nothing is up, skipping AWS sweep" >&2
  REGION=""
fi

if [[ -n "$REGION" ]]; then
  # ---------------------------------------------------- 1. raw orphans --
  ORPHAN_IDS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && ORPHAN_IDS+=("$line")
  done < <(aws ec2 describe-instances --region "$REGION" \
    --filters "Name=tag:DemoScenario,Values=decommission-inventory" \
              "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[].InstanceId' --output text | tr '\t' '\n')

  if ((${#ORPHAN_IDS[@]} > 0)); then
    echo "==> terminating ${#ORPHAN_IDS[@]} tagged orphan(s): ${ORPHAN_IDS[*]}"
    aws ec2 terminate-instances --region "$REGION" --instance-ids "${ORPHAN_IDS[@]}" >/dev/null
    aws ec2 wait instance-terminated --region "$REGION" --instance-ids "${ORPHAN_IDS[@]}"
  else
    echo "==> no tagged orphans found"
  fi

  # ------------------------------------------- 2. decommission.sh's AMIs --
  # decommission.sh tags the AMIs it bakes with DecommissionedFrom; those
  # AMIs (and their backing snapshots) are NOT Terraform-managed and NOT
  # covered by the instance sweep above.
  AMI_IDS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && AMI_IDS+=("$line")
  done < <(aws ec2 describe-images --region "$REGION" --owners self \
    --filters "Name=tag:DemoScenario,Values=decommission-inventory" \
    --query 'Images[].ImageId' --output text | tr '\t' '\n')

  if ((${#AMI_IDS[@]} > 0)); then
    echo "==> found ${#AMI_IDS[@]} decommission AMI(s) to clean up: ${AMI_IDS[*]}"
    for ami in "${AMI_IDS[@]}"; do
      state="$(aws ec2 describe-images --region "$REGION" --image-ids "$ami" --query 'Images[0].State' --output text)"
      if [[ "$state" == "pending" ]]; then
        # Bounded poll instead of the `timeout` command — `timeout` isn't
        # shipped on macOS (it's `coreutils`' `gtimeout`), and this needs
        # to work on the machine the scenario is filmed from.
        echo "    ${ami} still pending, waiting up to 10 min..."
        deadline=$(($(date +%s) + 600))
        while [[ "$state" == "pending" ]] && (($(date +%s) < deadline)); do
          sleep 10
          state="$(aws ec2 describe-images --region "$REGION" --image-ids "$ami" --query 'Images[0].State' --output text)"
        done
        if [[ "$state" == "pending" ]]; then
          echo "    ${ami} did not leave pending within 10 min — leaving it for a manual pass" >&2
          continue
        fi
      fi

      if [[ "$state" == "available" || "$state" == "failed" ]]; then
        echo "    deregistering ${ami}"
        aws ec2 deregister-image --region "$REGION" --image-id "$ami"
      fi
    done
  else
    echo "==> no decommission AMIs found"
  fi

  # ------------------------------------------------- 3. tagged snapshots --
  # Catches snapshots from two sources: decommission.sh's AMIs (deregister
  # detaches the AMI record but leaves the backing snapshot behind), and
  # findings-report.sh's scan-temp snapshots if a run was interrupted
  # before it could clean up after itself. Tag-based, not AMI-linked, so
  # it doesn't matter which source left them.
  SNAP_IDS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && SNAP_IDS+=("$line")
  done < <(aws ec2 describe-snapshots --region "$REGION" --owner-ids self \
    --filters "Name=tag:DemoScenario,Values=decommission-inventory" \
    --query 'Snapshots[].SnapshotId' --output text | tr '\t' '\n')

  if ((${#SNAP_IDS[@]} > 0)); then
    echo "==> deleting ${#SNAP_IDS[@]} tagged snapshot(s): ${SNAP_IDS[*]}"
    for snap in "${SNAP_IDS[@]}"; do
      aws ec2 delete-snapshot --region "$REGION" --snapshot-id "$snap" || true
    done
  else
    echo "==> no tagged snapshots found"
  fi

  # -------------------------------------- 4. leaked volumes (see decommission.sh) --
  # decommission.sh disables DeleteOnTermination on the root volume before
  # terminating, on purpose, so the in-flight create-image snapshot can't
  # be raced by the volume disappearing. That leaves the (now-detached)
  # volume behind, tagged the same way, for exactly this sweep to catch.
  VOL_IDS=()
  while IFS= read -r line; do
    [[ -n "$line" ]] && VOL_IDS+=("$line")
  done < <(aws ec2 describe-volumes --region "$REGION" \
    --filters "Name=tag:DemoScenario,Values=decommission-inventory" \
              "Name=status,Values=available" \
    --query 'Volumes[].VolumeId' --output text | tr '\t' '\n')

  if ((${#VOL_IDS[@]} > 0)); then
    echo "==> deleting ${#VOL_IDS[@]} leaked volume(s) from decommission.sh: ${VOL_IDS[*]}"
    for vol in "${VOL_IDS[@]}"; do
      aws ec2 delete-volume --region "$REGION" --volume-id "$vol" || true
    done
  else
    echo "==> no leaked volumes found"
  fi
fi

# --------------------------------------------------------------- terraform --
if [[ -f backend.hcl ]] && [[ -d .terraform ]]; then
  terraform destroy -auto-approve
else
  echo "==> no local Terraform state found to destroy (already torn down, or never initialized here)"
fi

echo "==> down. Account should now have zero decommission-inventory resources."
