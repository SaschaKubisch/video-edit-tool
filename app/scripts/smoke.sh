#!/bin/sh
# Opens a folder of generated clips through the running app, goes through each state of the
# window, checks it and takes a screenshot of it. Exit 0 means every check passed.
# Screenshots go to SMOKE_SHOTS (default app/.build/smoke-shots); taking them needs the
# screen recording permission for the terminal.
# smoke.sh relink checks saving a film and finding moved clips instead, smoke.sh edit the
# editing of the timeline by mouse and keys.
# smoke.sh mixed puts a camera clip and a screen recording on one timeline, tries each
# picture setting, and checks the exported pictures and sound.
# smoke.sh colour checks the looks per clip and the question about an unknown clip.
# smoke.sh levels changes the film's sound values and the crossfade of one cut, saves, opens
# and exports, and measures the exported file with ffmpeg.
# smoke.sh switching changes from clip to clip VE_CHANGES times (500) and takes no screenshots.
set -eu
mode=${1:-states}
case "$mode" in states | relink | edit | mixed | colour | levels | switching) ;; *) echo "usage: smoke.sh [relink|edit|mixed|colour|levels|switching]"; exit 64 ;; esac
if [ "$mode" = levels ] && ! command -v ffmpeg >/dev/null; then
    echo "smoke: FAILED, ffmpeg is missing: the exported file cannot be measured" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
export APP=.build/smoke/VideoEdit.app BUNDLE_ID=local.video-edit.smoke
./scripts/build-app.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swift run make-clips "$work"
shots=${SMOKE_SHOTS:-$PWD/.build/smoke-shots}
mkdir -p "$shots"
if [ "$mode" = switching ]; then
    # The generated clips with and without sound, in one folder.
    mkdir "$work/switching"
    cp "$work/clips/a.mov" "$work/clips/b.mov" "$work/clips/c.mp4" "$work/sound"/C00?.mov "$work/switching/"
    VE_SMOKE=switching VE_TIMEOUT=600 VE_FOLDER="$work/switching" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    echo "smoke: OK"
    exit 0
fi
if [ "$mode" = relink ]; then
    names='26-unsaved 27-close-asks 28-saved 29-save-refused 30-missing 31-wrong-file 32-found 33-film-again
        34-newer-version 35-leaving-unsaved'
    # A file with a clip's name and another length, for the refusal.
    mkdir "$work/wrong"
    cp "$work/clips/b.mov" "$work/wrong/a.mov"
    for name in $names; do rm -f "$shots/walkthrough-$name-1280x800.png"; done
    mkdir "$work/out"
    # An unsaved film, the app killed, and started again. A start that opens no window
    # says nothing, so it is given two minutes.
    rm -f "$shots/walkthrough-36-restored-1280x800.png"
    run() {
        VE_SMOKE=$1 VE_FOLDER="$work/clips" VE_SHOTS="$shots" \
            perl -e 'alarm 120; exec @ARGV' "$APP/Contents/MacOS/VideoEdit"
    }
    status=0
    run crash || status=$?
    [ "$status" -eq 137 ] || { echo "smoke: FAILED, the run to be killed ended with $status"; exit 1; }
    run restored || { echo "smoke: FAILED after the kill (exit $?)"; exit 1; }
    [ -s "$shots/walkthrough-36-restored-1280x800.png" ] || { echo "smoke: FAILED, no screenshot 36-restored"; exit 1; }
    sips -z 800 1280 "$shots/walkthrough-36-restored-1280x800.png" >/dev/null
    # Not the two runs above: they need macOS to bring the unsaved film back.
    VE_SMOKE=relink VE_TIMEOUT=300 VE_OUT="$work/out" VE_FOLDER="$work/clips" VE_SHOTS="$shots" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    # The run ends by quitting with a change in the saved film: it must be in the file.
    grep -q '"width" : 4096' "$work/out/farm day.videoedit" ||
        { echo "smoke: FAILED, the change was lost on quitting"; exit 1; }
    echo "smoke: ok     quit: the change to the saved film is in its file"
    for name in $names; do
        [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
        sips -z 800 1280 "$shots/walkthrough-$name-1280x800.png" >/dev/null
    done
    echo "smoke: OK, screenshots in $shots"
    exit 0
fi
if [ "$mode" = mixed ]; then
    names='70-mixed-as-is 71-mixed-fit 72-mixed-fill 73-mixed-undone 74-mixed-exported 75-mixed-exported-text'
    for name in $names; do rm -f "$shots/walkthrough-$name-1280x800.png"; done
    rm -f "$shots/invariant-I2-mixed-one-composition-1280x800.png"
    swift run make-clips "$work" mixed
    mkdir "$work/out"
    VE_SMOKE=mixed VE_TIMEOUT=600 VE_OUT="$work/out" VE_FOLDER="$work/mixed" VE_SHOTS="$shots" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    for name in $names; do
        [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
        sips -z 800 1280 "$shots/walkthrough-$name-1280x800.png" >/dev/null
    done
    [ -s "$shots/invariant-I2-mixed-one-composition-1280x800.png" ] ||
        { echo "smoke: FAILED, no screenshot of invariant I2"; exit 1; }
    sips -z 800 1280 "$shots/invariant-I2-mixed-one-composition-1280x800.png" >/dev/null
    echo "smoke: OK, screenshots in $shots"
    exit 0
fi
if [ "$mode" = levels ]; then
    names='80-levels-measuring 81-levels-measured 82-levels-changed 83-levels-refused 84-levels-cut
        85-levels-undone 86-levels-reopened 87-levels-export-measuring 88-levels-exported'
    for name in $names; do rm -f "$shots/walkthrough-$name-1280x800.png"; done
    rm -f "$shots/invariant-I2-levels-one-composition-1280x800.png"
    swift run make-clips "$work" levels
    mkdir "$work/out"
    VE_SMOKE=levels VE_TIMEOUT=600 VE_OUT="$work/out" VE_FOLDER="$work/levels" VE_SHOTS="$shots" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    # The film was set to -18 LUFS, peak -1 dBTP.
    ffmpeg -hide_banner -nostdin -i "$work/out/levels.mp4" -map 0:a:0 -af ebur128=peak=true -f null - 2>"$work/r128.txt"
    awk '/Summary:/ { s = 1 } s && $1 == "I:" { i = $2 } s && $1 == "Peak:" { p = $2 }
        END { printf "smoke:        ffmpeg measures the file: %s LUFS, true peak %s dBTP\n", i, p
              exit !(i != "" && p != "" && i >= -18.5 && i <= -17.5 && p <= -1.0) }' "$work/r128.txt" ||
        { echo "smoke: FAILED, the exported file is not at -18 LUFS (0.5) under -1 dBTP"; exit 1; }
    echo "smoke: ok     the exported file is at the film's values"
    for name in $names; do
        [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
        sips -z 800 1280 "$shots/walkthrough-$name-1280x800.png" >/dev/null
    done
    [ -s "$shots/invariant-I2-levels-one-composition-1280x800.png" ] ||
        { echo "smoke: FAILED, no screenshot of invariant I2"; exit 1; }
    sips -z 800 1280 "$shots/invariant-I2-levels-one-composition-1280x800.png" >/dev/null
    echo "smoke: OK, screenshots in $shots"
    exit 0
fi
if [ "$mode" = colour ]; then
    names='60-colour-log 61-colour-asks 62-colour-marked 63-colour-arri 64-colour-lut 65-colour-lut-missing
        66-colour-export'
    for name in $names; do rm -f "$shots/walkthrough-$name-1280x800.png"; done
    VE_SMOKE=colours VE_TIMEOUT=300 VE_FOLDER="$work/colour" VE_SHOTS="$shots" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    for name in $names; do
        [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
        sips -z 800 1280 "$shots/walkthrough-$name-1280x800.png" >/dev/null
    done
    echo "smoke: OK, screenshots in $shots"
    exit 0
fi
if [ "$mode" = edit ]; then
    names='41-selected 42-trim-dragging 43-moving 44-split 45-refused 46-deleted 47-zoomed 48-playing-on
        49-typing 50-all-deleted 51-back'
    for name in $names; do rm -f "$shots/walkthrough-$name-1280x800.png"; done
    mkdir "$work/out"
    VE_SMOKE=edit VE_TIMEOUT=300 VE_OUT="$work/out" VE_FOLDER="$work/clips" VE_SHOTS="$shots" \
        "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || { echo "smoke: FAILED (exit $?)"; exit 1; }
    for name in $names; do
        [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
        sips -z 800 1280 "$shots/walkthrough-$name-1280x800.png" >/dev/null
    done
    echo "smoke: OK, screenshots in $shots"
    exit 0
fi
rm -f "$shots"/walkthrough-*.png
mkdir "$work/out"
status=0
# macOS may offer to reopen windows after a stopped run, and the app then waits for an answer.
VE_SMOKE=states VE_OUT="$work/out" VE_FOLDER="$work/clips" VE_EMPTY="$work/empty" VE_SHOTS="$shots" \
    "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || status=$?
[ "$status" -eq 0 ] || { echo "smoke: FAILED (exit $status)"; exit 1; }
# One screenshot of each state of the design brief.
for name in 01-start 02-folder-error 03-empty-folder 04-reading 05-clips 06-opening 07-playing \
    08-scrubbed 09-unreadable-clip 10-clip-cannot-play 11-chat-hidden 12-extension-off \
    13-extension-missing 14-file-dropped 15-timeline 16-film-playhead 17-film-playing 18-other-rate \
    19-export-button 20-export-refused 21-export-ready 22-exporting 23-export-cancelled 24-export-done \
    25-export-replace 26-sound-matched 27-sound-failed 28-sound-none 29-sound-corrected \
    30-sound-matched-again 37-sound-saved 38-recording-missing 39-sound-uncertain 40-sound-confirmed \
    90-playing-on-by-itself 91-playback-stopped 92-export-no-progress; do
    [ -s "$shots/walkthrough-$name-1280x800.png" ] || { echo "smoke: FAILED, no screenshot $name"; exit 1; }
done
for shot in "$shots"/*.png; do sips -z 800 1280 "$shot" >/dev/null; done
echo "smoke: OK, screenshots in $shots"
