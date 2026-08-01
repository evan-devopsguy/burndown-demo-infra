#!/usr/bin/env bash
# Bring the scenario up from a clean account. Idempotent for the Terraform
# half; the out-of-band seeding below is NOT idempotent — it always launches
# a fresh batch, so don't re-run this against an account that already has
# the orphans in it (down.sh first). Usage:
#
#   ./up.sh                                  # auto-resolve both orphan AMIs
#   ./up.sh <dev-ami-id> <al2-ami-id>      # pin them yourself (see below)
#
# Slow parts to schedule shots around: the 6 orphans boot to `running` before
# they can be stopped (EC2 requires it) — budget ~2–3 min for that, then
# ~1 min more for all of them to settle into `stopped`. Terraform's half
# (VPC + one instance) is done in under a minute.
set -euo pipefail
cd "$(dirname "$0")"
export AWS_PAGER=""

if [[ ! -f backend.hcl ]]; then
  echo "backend.hcl missing — copy backend.hcl.example and set the bucket from bootstrap's state_bucket output" >&2
  exit 1
fi

# ------------------------------------------------------------- the anchor --

terraform init -backend-config=backend.hcl -input=false
terraform apply -auto-approve

REGION="$(terraform output -raw region)"
SUBNET_ID="$(terraform output -raw orphan_subnet_id)"
SG_ID="$(terraform output -raw orphan_security_group_id)"

# ------------------------------------------------------- resolve old AMIs --
#
# Real orphans accumulate for years, so a scanner needs to find a real,
# CVE-laden base image. Vendors deregister old AMI builds aggressively
# (verified live 2026-08: Ubuntu 18.04 is gone entirely from us-east-1, and
# Amazon Linux 2 only keeps recent builds), so "an AMI built years ago" is
# not reliably launchable — and (verified live) an image fully patched at
# its distro's EOL scans near-CLEAN forever after, because the distro stops
# publishing the advisories fix-based matching needs. What actually yields
# real, growing CVE counts: an OLD BUILD of a STILL-SUPPORTED OS. Debian
# keeps ~2-year-old AMI builds registered (Canonical/Amazon prune to recent
# ones), so the dev boxes use the oldest surviving Debian 12 build; the CI
# runners use Amazon Linux 2 (EOL 2026-06) for OS variety in the inventory.

# Resolves to 4 tab-separated fields: ImageId, CreationDate, RootDeviceName,
# Name — Name last and read into the final `read` variable on purpose, so a
# stray space in an AMI name (none of Canonical's/Amazon's have one today,
# but nothing guarantees that forever) gets absorbed there instead of
# shifting RootDeviceName. The root device name matters downstream —
# Ubuntu's is /dev/sda1, Amazon Linux's is /dev/xvda, and getting it wrong
# doesn't error, it silently attaches a SECOND, empty root volume alongside
# the real one (see launch_orphan below).
resolve_ami() {
  local label="$1" owners="$2" name_filter="$3"
  local result
  # [:1] = the OLDEST build still registered. The vendor prunes from the old
  # end, so this is as old as this OS gets in this region today.
  result="$(aws ec2 describe-images --region "$REGION" --owners "$owners" \
    --filters "Name=name,Values=${name_filter}" \
              "Name=state,Values=available" \
              "Name=architecture,Values=x86_64" \
              "Name=root-device-type,Values=ebs" \
              "Name=virtualization-type,Values=hvm" \
    --query "sort_by(Images, &CreationDate)[:1].[ImageId,CreationDate,RootDeviceName,Name]" \
    --output text)"
  # NOTE: callers run this inside $(...), where `exit` only kills the
  # subshell — the caller MUST check for an empty result (require_ami below).
  if [[ -z "$result" ]]; then
    echo "==> could not resolve a $label AMI (owners=$owners, filter=$name_filter)" >&2
    echo "    pass a known-good AMI id explicitly: ./up.sh <dev-ami-id> <al2-ami-id>" >&2
    return 1
  fi
  echo "$result"
}

# $(resolve_ami) swallows exit codes — a failed resolve reaches the caller as
# an empty string, so every resolve is followed by this hard gate.
require_ami() {
  local label="$1" ami="$2"
  if [[ -z "$ami" || "$ami" == "None" ]]; then
    echo "==> no AMI resolved for ${label} — aborting before launching anything" >&2
    exit 1
  fi
}

# When an AMI id is pinned via $1/$2 instead of resolved, we still need its
# root device name — look it up rather than assuming.
root_device_of() {
  aws ec2 describe-images --region "$REGION" --image-ids "$1" --query 'Images[0].RootDeviceName' --output text
}

if [[ -n "${1:-}" ]]; then
  DEV_AMI="$1"
  DEV_ROOT_DEVICE="$(root_device_of "$DEV_AMI")"
  DEV_INFO="${DEV_AMI} (pinned, root device ${DEV_ROOT_DEVICE})"
else
  # 136693071363 is Debian's own published, public AMI-owner id — documented
  # on wiki.debian.org/Cloud/AmazonEC2Image, not a secret or an internal
  # account.
  read -r DEV_AMI DEV_AMI_DATE DEV_ROOT_DEVICE DEV_AMI_NAME <<<"$(resolve_ami "Debian 12 (old build, supported)" \
    "136693071363" "debian-12-amd64-*")" || true
  require_ami "Debian 12 (old build, supported)" "${DEV_AMI:-}"
  DEV_INFO="${DEV_AMI} (${DEV_AMI_DATE}, ${DEV_AMI_NAME}, root device ${DEV_ROOT_DEVICE})"
fi

if [[ -n "${2:-}" ]]; then
  AL2_AMI="$2"
  AL2_ROOT_DEVICE="$(root_device_of "$AL2_AMI")"
  AL2_INFO="${AL2_AMI} (pinned, root device ${AL2_ROOT_DEVICE})"
else
  read -r AL2_AMI AL2_DATE AL2_ROOT_DEVICE AL2_NAME <<<"$(resolve_ami "Amazon Linux 2 (EOL)" \
    "amazon" "amzn2-ami-hvm-*-x86_64-gp2")" || true
  require_ami "Amazon Linux 2 (EOL)" "${AL2_AMI:-}"
  AL2_INFO="${AL2_AMI} (${AL2_DATE}, ${AL2_NAME}, root device ${AL2_ROOT_DEVICE})"
fi

require_ami "dev-box AMI (pinned or resolved)" "${DEV_AMI:-}"
require_ami "Amazon Linux 2 (pinned or resolved)" "${AL2_AMI:-}"
echo "==> dev boxes + mystery instance will boot from Debian ${DEV_INFO}"
echo "==> CI runner leftovers will boot from Amazon Linux 2 ${AL2_INFO}"

# ------------------------------------------------------------ the seeding --
#
# Every orphan carries DemoScenario=decommission-inventory so down.sh's
# tag sweep can find and remove all of them without needing this script's
# state. The "mystery" instance carries ONLY that tag — no Name, no Project,
# no Owner — so scripts/inventory.sh has a genuinely untagged box to flag.

# --tag-specifications takes CLI *shorthand* here (Key=,Value= — no quotes,
# no JSON braces): mixing JSON-style Tags into the shorthand form is a
# ParamValidation error. Tag values in this file must stay free of commas,
# spaces, and quotes for that to hold.
launch_orphan() {
  local ami="$1" root_device="$2" tags_shorthand="$3"
  aws ec2 run-instances --region "$REGION" \
    --image-id "$ami" \
    --instance-type t3.micro \
    --subnet-id "$SUBNET_ID" \
    --security-group-ids "$SG_ID" \
    --block-device-mappings "[{\"DeviceName\":\"${root_device}\",\"Ebs\":{\"VolumeType\":\"gp3\",\"VolumeSize\":8}}]" \
    --tag-specifications "ResourceType=instance,Tags=[${tags_shorthand}]" \
    --query 'Instances[0].InstanceId' --output text
}

echo "==> launching 3 dev-box orphans"
DEV_IDS=()
for name in dev-jsmith-tmp dev-mgarcia-poc dev-tlee-scratch; do
  id="$(launch_orphan "$DEV_AMI" "$DEV_ROOT_DEVICE" "{Key=Name,Value=${name}},{Key=Project,Value=legacy-migration},{Key=DemoScenario,Value=decommission-inventory}")"
  echo "    ${name} -> ${id}"
  DEV_IDS+=("$id")
done

echo "==> launching 1 untagged mystery orphan"
MYSTERY_ID="$(launch_orphan "$DEV_AMI" "$DEV_ROOT_DEVICE" '{Key=DemoScenario,Value=decommission-inventory}')"
echo "    (no Name/Project/Owner) -> ${MYSTERY_ID}"

echo "==> launching 2 CI-runner-leftover orphans"
CI_IDS=()
for name in ci-runner-04 ci-runner-07; do
  id="$(launch_orphan "$AL2_AMI" "$AL2_ROOT_DEVICE" "{Key=Name,Value=${name}},{Key=CreatedBy,Value=old-pipeline},{Key=DemoScenario,Value=decommission-inventory}")"
  echo "    ${name} -> ${id}"
  CI_IDS+=("$id")
done

ALL_IDS=("${DEV_IDS[@]}" "$MYSTERY_ID" "${CI_IDS[@]}")

echo "==> waiting for all 6 orphans to reach running (EC2 requires running before stop)"
aws ec2 wait instance-running --region "$REGION" --instance-ids "${ALL_IDS[@]}"

echo "==> stopping all 6 orphans"
aws ec2 stop-instances --region "$REGION" --instance-ids "${ALL_IDS[@]}" >/dev/null
aws ec2 wait instance-stopped --region "$REGION" --instance-ids "${ALL_IDS[@]}"

echo
echo "==> up. 1 production anchor (running) + 6 stopped orphans seeded."
echo "==> Note for the shot: every orphan's LaunchTime is today — the stale"
echo "    OS on the disk (a 2-year-old Debian 12 build / EOL Amazon Linux 2)"
echo "    is what carries the archaeology, not the instance's launch time."
echo "    scripts/inventory.sh surfaces the AMI name/date columns for that."
echo "==> next: ./scripts/inventory.sh"
