#!/usr/bin/env bash
# Bake the golden image AMI(s).
#
#   ./build.sh full            # one mode
#   ./build.sh all             # full, deleted, surgical — the whole shoot kit
#
# Windows bakes run 30–60 min each. AMIs persist between shoots; rebake only
# when the image contents change.
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:?usage: ./build.sh <full|deleted|surgical|all>}"

packer init .

bake() {
  echo "==> baking bundle_mode=$1"
  packer build -var "bundle_mode=$1" .
}

if [[ "$MODE" == "all" ]]; then
  for m in full deleted surgical; do bake "$m"; done
else
  bake "$MODE"
fi

echo "==> done. AMI ids:"
aws ec2 describe-images --owners self \
  --filters "Name=tag:scenario,Values=load-bearing-vulnerable-bundle" \
  --query 'reverse(sort_by(Images,&CreationDate))[].[ImageId,Name]' --output table
