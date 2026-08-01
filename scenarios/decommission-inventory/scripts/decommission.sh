#!/usr/bin/env bash
# Snapshot-before-delete, then terminate. Refuses to run on any instance
# that doesn't pass scripts/safety-sweep.sh — re-run fresh every time, not
# read from a marker, so a stale pass from an hour ago can't be trusted.
#
#   ./decommission.sh <instance-id> [instance-id ...]
#
# For each instance: bake an AMI (tagged DecommissionedFrom + Date), then
# terminate immediately — do NOT wait for the AMI to leave `pending`. See
# the DeleteOnTermination note below for why that's safe.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${SCRIPT_DIR}/.."
export AWS_PAGER=""

if (($# == 0)); then
  echo "usage: ./decommission.sh <instance-id> [instance-id ...]" >&2
  exit 1
fi

REGION="$(terraform output -raw region)"
DATE_TAG="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "==> running the safety sweep on all $# instance(s) first"
if ! "${SCRIPT_DIR}/safety-sweep.sh" "$@"; then
  echo "==> safety sweep FAILED for at least one instance — refusing to decommission anything" >&2
  exit 1
fi
echo "==> safety sweep passed for all instances"
echo

for id in "$@"; do
  echo "== decommissioning ${id} ================================================"

  # Root device name varies by AMI family (Ubuntu /dev/sda1, Amazon Linux
  # /dev/xvda) — read it off the instance itself rather than assuming, or
  # modify-instance-attribute below either errors or silently no-ops and
  # DeleteOnTermination stays true.
  read -r vol_id device_name <<<"$(aws ec2 describe-instances --region "$REGION" --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].[Ebs.VolumeId,DeviceName]' --output text)"

  # DeleteOnTermination stays false from here on: create-image's snapshot
  # runs in the background after we return, and the default root-volume
  # behavior is to delete the volume the moment the instance terminates.
  # If that race loses, the in-flight snapshot loses its source. Disabling
  # it means termination can happen immediately (per spec: we do not block
  # on snapshot completion) while the snapshot still has a volume to read
  # from. The cost is a volume that outlives the instance — tag it so
  # down.sh's sweep can find and delete it once the AMI is confirmed done.
  aws ec2 modify-instance-attribute --region "$REGION" --instance-id "$id" \
    --block-device-mappings "[{\"DeviceName\":\"${device_name}\",\"Ebs\":{\"DeleteOnTermination\":false}}]"
  aws ec2 create-tags --region "$REGION" --resources "$vol_id" \
    --tags Key=DemoScenario,Value=decommission-inventory Key=DecommissionedFrom,Value="$id"

  # Two tag-specifications, not one: create-image lets you tag the AMI and
  # its backing snapshot in the same call. Without the second one, the
  # snapshot comes back untagged — deregister-image drops the AMI record
  # but leaves that snapshot behind, invisible to down.sh's tag-based sweep.
  image_id="$(aws ec2 create-image --region "$REGION" --instance-id "$id" \
    --name "decommission-inventory-${id}-$(date -u +%Y%m%d%H%M%S)" \
    --no-reboot \
    --tag-specifications \
      "ResourceType=image,Tags=[{Key=DemoScenario,Value=decommission-inventory},{Key=DecommissionedFrom,Value=${id}},{Key=Date,Value=${DATE_TAG}}]" \
      "ResourceType=snapshot,Tags=[{Key=DemoScenario,Value=decommission-inventory},{Key=DecommissionedFrom,Value=${id}},{Key=Date,Value=${DATE_TAG}}]" \
    --query 'ImageId' --output text)"
  echo "    archival AMI kicked off: ${image_id} (not waiting for it to finish — that's the point)"
  echo "    root volume ${vol_id} (${device_name}) left behind on purpose; down.sh sweeps it once the AMI completes"

  aws ec2 terminate-instances --region "$REGION" --instance-ids "$id" >/dev/null
  echo "    terminate-instances issued for ${id}"
  echo
done

echo "==> done. Track AMI completion with:"
echo "      aws ec2 describe-images --region ${REGION} --owners self --filters Name=tag:DemoScenario,Values=decommission-inventory --query 'Images[].[ImageId,State]' --output table"
