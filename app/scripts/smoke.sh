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
rm -f "$shots"/walkthrough-*.png
mkdir "$work/out"
status=0
# macOS may offer to reopen windows after a stopped run, and the app then waits for an answer.
VE_SMOKE=states VE_OUT="$work/out" VE_FOLDER="$work/clips" VE_EMPTY="$work/empty" VE_SHOTS="$shots" \
    .build/VideoEdit.app/Contents/MacOS/VideoEdit -ApplePersistenceIgnoreState YES || status=$?
[ "$status" -eq 0 ] || { echo "smoke: FAILED (exit $status)"; exit 1; }
# One screenshot of each state of the design brief.
for name in 01-start 02-folder-error 03-empty-folder 04-reading 05-clips 06-opening 07-playing \
    08-scrubbed 09-unreadable-clip 10-clip-cannot-play 11-chat-hidden 12-extension-off \
    13-extension-missing 14-file-dropped 15-timeline 16-film-playhead 17-film-playing 18-other-rate \
    19-export-button 20-export-refused 21-export-ready 22-exporting 23-export-cancelled 24-export-done \
    25-export-replace 26-sound-matched 27-sound-failed 28-sound-none 29-sound-corrected \
    30-sound-matched-again; do
    [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
done
for shot in "$shots"/*.png; do sips -z 800 1280 "$shot" >/dev/null; done
echo "smoke: OK, screenshots in $shots"
