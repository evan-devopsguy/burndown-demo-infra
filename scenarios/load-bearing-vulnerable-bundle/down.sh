#!/usr/bin/env bash
# Tear the scenario down. AMIs and their snapshots deliberately persist
# (30–60 min to rebake, cents to keep) — everything else dies here.
# This scenario has no out-of-band resources; destroy covers it all.
set -euo pipefail
cd "$(dirname "$0")"

terraform destroy -auto-approve -var "initial_ami_id=unused-at-destroy"

echo "==> down. Reminder: golden AMIs persist by design — sweep with the tag"
echo "    scenario=load-bearing-vulnerable-bundle if you want them gone too."
