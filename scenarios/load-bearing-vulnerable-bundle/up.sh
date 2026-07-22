#!/usr/bin/env bash
# Bring the scenario up from a clean account. Idempotent; safe to re-run
# mid-shoot. Usage:
#
#   ./up.sh <good-ami-id>        # AMI from images/contoso-golden bundle_mode=full
#
# Slow provisioners to schedule shots around: ALB ~2–3 min, Windows boot
# ~4–7 min, then the health-check grace period (420 s default).
set -euo pipefail
cd "$(dirname "$0")"

AMI_ID="${1:?usage: ./up.sh <good-ami-id>}"

if [[ ! -f backend.hcl ]]; then
  echo "backend.hcl missing — copy backend.hcl.example and set the bucket from bootstrap's state_bucket output" >&2
  exit 1
fi

terraform init -backend-config=backend.hcl -input=false
terraform apply -auto-approve -var "initial_ami_id=${AMI_ID}"

echo
echo "==> up. Watch it come healthy with:  ./scripts/watch-replace-loop.sh"
echo "==> service URL:  $(terraform output -raw alb_url)"
