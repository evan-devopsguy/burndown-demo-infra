#!/usr/bin/env bash
# Scan the vendor-bundle payload the way the episode does it on camera.
#
#   ./scan-bundle.sh            # scan the full bundle — flags the legacy DLL
#   ./scan-bundle.sh surgical   # scan the post-fix layout — comes back clean
#   ./scan-bundle.sh <mode> --ci  # assert the expected result (exit nonzero on surprise)
#
# The Critical hit is GHSA-2cwj-8chv-9pp9 (CVE-2018-1285): XXE in log4net
# 1.2.10, detected from the DLL's own PE metadata — no manifest needed.
set -euo pipefail
cd "$(dirname "$0")/../../.."

MODE="${1:-full}"
CI="${2:-}"
BUNDLE="images/contoso-golden/files/vendor-bundle"

if [[ "$MODE" == "surgical" ]]; then
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  cp -R "$BUNDLE/ContosoTools" "$WORK/"
  rm -rf "$WORK/ContosoTools/diag/legacy-logging"
  TARGET="$WORK"
else
  TARGET="$BUNDLE"
fi

OUT="$(grype "dir:$TARGET" -o table 2>/dev/null)"
echo "$OUT"

# The table names the package; show WHERE it lives — the "three folders deep"
# beat. (grype's default table omits file locations.)
echo
echo "-- flagged file --------------------------------------------------"
FLAGGED="$(find "$TARGET" -name 'log4net.dll' | sed "s|^$TARGET/||; s|/|\\\\|g")"
echo "${FLAGGED:-(none — bundle is clean)}"

if [[ "$CI" == "--ci" ]]; then
  if [[ "$MODE" == "full" ]]; then
    echo "$OUT" | grep -q 'GHSA-2cwj-8chv-9pp9' \
      && echo 'CI check ok: full bundle is flagged Critical' \
      || { echo 'CI check FAILED: expected the log4net Critical finding' >&2; exit 1; }
  else
    echo "$OUT" | grep -qE 'Critical|High' \
      && { echo 'CI check FAILED: surgical layout should be clean' >&2; exit 1; } \
      || echo 'CI check ok: surgical layout has no High/Critical findings'
  fi
fi
