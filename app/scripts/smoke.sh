#!/bin/sh
# Opens a folder of generated clips through the running app, goes through each state of the
# window, checks it and takes a screenshot of it. Exit 0 means every check passed.
# Screenshots go to SMOKE_SHOTS (default app/.build/smoke-shots); taking them needs the
# screen recording permission for the terminal.
set -eu
cd "$(dirname "$0")/.."
./scripts/build-app.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swift run make-clips "$work"
shots=${SMOKE_SHOTS:-$PWD/.build/smoke-shots}
mkdir -p "$shots"
status=0
VE_SMOKE=states VE_FOLDER="$work/clips" VE_EMPTY="$work/empty" VE_SHOTS="$shots" \
    .build/VideoEdit.app/Contents/MacOS/VideoEdit || status=$?
[ "$status" -eq 0 ] || { echo "smoke: FAILED (exit $status)"; exit 1; }
for shot in "$shots"/*.png; do sips -z 800 1280 "$shot" >/dev/null; done
echo "smoke: OK, screenshots in $shots"
