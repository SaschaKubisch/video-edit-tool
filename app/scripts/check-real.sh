#!/bin/sh
# Runs the app on real recordings:  BRAW_CLIPS=FOLDER app/scripts/check-real.sh open|playback|export|match
# match pairs the folder's clips with its WAV files, prints each offset, and checks on an
# export of a few seconds that the recording is at that place; it opens all files.
# open reads the folder, plays and scrubs; export writes a film of a few seconds of the
# folder's clips at 3840x2160 and 4096x2160 to a temporary folder, checks and removes it.
# The folder is only read; its listing is compared before and after.
# LIMIT (default 8) is the number of files opened, spread evenly over the folder;
# LIMIT=0 opens all of them. Exit 2: the drive or the folder is missing.
set -eu
# check-real.sh playback plays films of cuts from the folder and writes the frame counts to
# .build/playback-report.md (PLAYBACK_REPORT to change it). The folder's clips set the rate.
mode=${1:-}
# Without this, macOS may ask before the window opens whether to restore the windows of a
# run that was killed, and the app then waits without ever starting the check. Hence the
# launch argument below.
case "$mode" in
    open) patience=300 ;;
    playback) patience=900 ;;
    export) patience=600 ;;
    match) patience=1800; LIMIT=${LIMIT:-0} ;;
    *) echo "usage: check-real.sh open|playback|export|match"; exit 64 ;;
esac
if [ -z "${BRAW_CLIPS:-}" ] || [ ! -d "${BRAW_CLIPS:-}" ]; then
    echo "check-real: the drive is missing. Set BRAW_CLIPS to a folder of real clips (now: '${BRAW_CLIPS:-}')." >&2
    exit 2
fi
clips=$(cd "$BRAW_CLIPS" && pwd)
cd "$(dirname "$0")/.."
export APP=.build/smoke/VideoEdit.app BUNDLE_ID=local.video-edit.smoke
./scripts/build-app.sh
listing() { ls -ldT "$clips" && ls -laT "$clips"; }
before=$(listing)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
status=0
VE_SMOKE="$mode" VE_FOLDER="$clips" VE_OUT="$out" VE_LIMIT="${LIMIT:-8}" VE_TIMEOUT="$patience" \
    VE_REPORT="${PLAYBACK_REPORT:-$PWD/.build/playback-report.md}" \
    "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || status=$?
[ "$(listing)" = "$before" ] || { echo "check-real: FAILED, the listing of $clips changed"; exit 1; }
echo "check-real: the listing of the folder is unchanged"
[ "$status" -eq 0 ] || { echo "check-real: FAILED (exit $status)"; exit 1; }
echo "check-real: OK"
