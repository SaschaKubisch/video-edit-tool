#!/bin/sh
# Runs the app on real recordings:  BRAW_CLIPS=FOLDER app/scripts/check-real.sh open|export
# open reads the folder, plays and scrubs; export writes a film of a few seconds of the
# folder's clips at 3840x2160 and 4096x2160 to a temporary folder, checks and removes it.
# The folder is only read; its listing is compared before and after.
# LIMIT (default 8) is the number of files opened, spread evenly over the folder;
# LIMIT=0 opens all of them. Exit 2: the drive or the folder is missing.
set -eu
mode=${1:-}
case "$mode" in open|export) ;; *) echo "usage: check-real.sh open|export"; exit 64 ;; esac
if [ -z "${BRAW_CLIPS:-}" ] || [ ! -d "${BRAW_CLIPS:-}" ]; then
    echo "check-real: the drive is missing. Set BRAW_CLIPS to a folder of real clips (now: '${BRAW_CLIPS:-}')." >&2
    exit 2
fi
clips=$(cd "$BRAW_CLIPS" && pwd)
cd "$(dirname "$0")/.."
./scripts/build-app.sh
listing() { ls -ldT "$clips" && ls -laT "$clips"; }
before=$(listing)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
status=0
VE_SMOKE="$mode" VE_FOLDER="$clips" VE_OUT="$out" VE_LIMIT="${LIMIT:-8}" VE_TIMEOUT=600 \
    .build/VideoEdit.app/Contents/MacOS/VideoEdit || status=$?
[ "$(listing)" = "$before" ] || { echo "check-real: FAILED, the listing of $clips changed"; exit 1; }
echo "check-real: the listing of the folder is unchanged"
[ "$status" -eq 0 ] || { echo "check-real: FAILED (exit $status)"; exit 1; }
echo "check-real: OK"
