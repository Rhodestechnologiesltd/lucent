#!/usr/bin/env bash
# Copies Lucent's logs and crash reports from a connected iPhone to "Lucent App/Test sessions".
#
# Needs: Xcode 15 or later; the iPhone connected by cable (or paired over Wi-Fi in Xcode),
# unlocked; Lucent installed from Xcode on that iPhone.
# Usage:  scripts/pull-logs.sh             (first connected iPhone)
#         scripts/pull-logs.sh "iPhone Patel"
#
# Nothing is uploaded anywhere: the files go from the phone straight to your Mac.
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=$(grep -m1 'PRODUCT_BUNDLE_IDENTIFIER' iosApp/project.yml | awk '{print $2}' | tr -d '"')
if [ -z "$BUNDLE_ID" ]; then
  echo "Could not read the bundle ID from iosApp/project.yml"; exit 1
fi

DEVICE="${1:-}"
if [ -z "$DEVICE" ]; then
  LIST=$(mktemp)
  xcrun devicectl list devices --json-output "$LIST" >/dev/null 2>&1 || true
  DEVICE=$(python3 - "$LIST" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1])).get("result", {}).get("devices", [])
except Exception:
    devices = []
phones = [d for d in devices if d.get("hardwareProperties", {}).get("platform") == "iOS"]
connected = [d for d in phones if d.get("connectionProperties", {}).get("tunnelState") == "connected"]
pick = (connected or phones or [None])[0]
print(pick["identifier"] if pick else "")
PY
)
  rm -f "$LIST"
fi
if [ -z "$DEVICE" ]; then
  echo "No iPhone found. Connect it with a cable, unlock it, trust this Mac, and try again."
  exit 1
fi

# Into "Lucent App/Test sessions", next to the project, where the review can read them.
OUT="$(cd .. && pwd)/Test sessions/Logs-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
echo "Copying Lucent logs ($BUNDLE_ID) from device $DEVICE ..."
if xcrun devicectl device copy from \
     --device "$DEVICE" \
     --domain-type appDataContainer \
     --domain-identifier "$BUNDLE_ID" \
     --source "Library/Application Support/Logs" \
     --destination "$OUT"; then
  echo "Done: $OUT"
  # The newest errors, as a quick first look.
  grep -h "\[ERROR\]\|\[WARN\]\|crashed" "$OUT"/*.log "$OUT"/*.txt 2>/dev/null | tail -n 40 || true
  open "$OUT"
else
  cat <<'HELP'
Copying failed. Two other ways to get the logs:
  1. On the iPhone: Lucent > ⓘ > Logs > Share all logs, then AirDrop to this Mac.
  2. In Xcode: Window > Devices and Simulators > your iPhone > Lucent > (…) > Download Container.
     Then right-click the .xcappdata file > Show Package Contents >
     AppData/Library/Application Support/Logs
HELP
  exit 1
fi
