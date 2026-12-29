#!/bin/sh
# Runs the app on real recordings:  BRAW_CLIPS=FOLDER app/scripts/check-real.sh open
# The folder is only read; its listing is compared before and after.
# LIMIT (default 8) is the number of files opened, spread evenly over the folder;
# LIMIT=0 opens all of them. Exit 2: the drive or the folder is missing.
set -eu
[ "${1:-}" = open ] || { echo "usage: check-real.sh open"; exit 64; }
if [ -z "${BRAW_CLIPS:-}" ] || [ ! -d "${BRAW_CLIPS:-}" ]; then
    echo "check-real: the drive is missing. Set BRAW_CLIPS to a folder of real clips (now: '${BRAW_CLIPS:-}')." >&2
    exit 2
fi
clips=$(cd "$BRAW_CLIPS" && pwd)
cd "$(dirname "$0")/.."
./scripts/build-app.sh
listing() { ls -ldT "$clips" && ls -laT "$clips"; }
before=$(listing)
status=0
VE_SMOKE=open VE_FOLDER="$clips" VE_LIMIT="${LIMIT:-8}" VE_TIMEOUT=300 \
    .build/VideoEdit.app/Contents/MacOS/VideoEdit || status=$?
[ "$(listing)" = "$before" ] || { echo "check-real: FAILED, the listing of $clips changed"; exit 1; }
echo "check-real: the listing of the folder is unchanged"
[ "$status" -eq 0 ] || { echo "check-real: FAILED (exit $status)"; exit 1; }
echo "check-real: OK"
