#!/bin/sh
# Runs the app on real recordings:  BRAW_CLIPS=FOLDER app/scripts/check-real.sh open|playback|export|match|colour|mixed
# mixed also needs MIXED_CLIPS, a folder with clips of other rates (a phone's, an export). It
# puts them, two .braw clips and a generated screen recording on one film, says what each was
# read as, compares every exported film frame with the source picture of its time and counts
# the frames of playback. Nothing of the clips is stored.
# colour reads the gamma of every .braw of the folder, draws one frame of three clips and
# compares them with the Python tool's picture (colour-compare.py). It needs the Python
# tool's environment (VE_PYTHON, else .venv of the checkout) and exits 2 without it.
# loudness matches the folder's sound, exports a film of up to five clips (8 s each) with
# the starting sound levels, and measures the file with ffmpeg against them: true peak at
# most the limit, loudness within 0.5 LU of the target unless the film is silent. It exits 2
# without ffmpeg.
# VE_LOOK (none, arri) and VE_LUT (a .cube file) set the looks of playback and export; export
# also runs with no look in every case.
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
    colour) patience=900 ;;
    loudness) patience=1800 ;;
    mixed) patience=1800 ;;
    *) echo "usage: check-real.sh open|playback|export|match|colour|loudness|mixed"; exit 64 ;;
esac
if [ -z "${BRAW_CLIPS:-}" ] || [ ! -d "${BRAW_CLIPS:-}" ]; then
    echo "check-real: the drive is missing. Set BRAW_CLIPS to a folder of real clips (now: '${BRAW_CLIPS:-}')." >&2
    exit 2
fi
if [ "$mode" = loudness ] && ! command -v ffmpeg >/dev/null; then
    echo "check-real: ffmpeg is missing: the exported file cannot be measured." >&2
    exit 2
fi
clips=$(cd "$BRAW_CLIPS" && pwd)
other=
if [ "$mode" = mixed ]; then
    if [ ! -d "${MIXED_CLIPS:-}" ]; then
        echo "check-real: the drive is missing. Set MIXED_CLIPS to a folder of phone or other clips (now: '${MIXED_CLIPS:-}')." >&2
        exit 2
    fi
    other=$(cd "$MIXED_CLIPS" && pwd)
fi
cd "$(dirname "$0")/.."
if [ "$mode" = colour ]; then
    # A worktree has no environment of its own: the one of the main checkout serves.
    python=${VE_PYTHON:-}
    [ -n "$python" ] || python=$PWD/../.venv/bin/python
    [ -x "$python" ] || python=$(cd "$(git rev-parse --git-common-dir)/.." && pwd)/.venv/bin/python
    if ! "$python" -c 'import numpy, vapoursynth' 2>/dev/null; then
        echo "check-real: the Python tool's environment is missing. Set VE_PYTHON (now: '$python')." >&2
        exit 2
    fi
fi
export APP=.build/smoke/VideoEdit.app BUNDLE_ID=local.video-edit.smoke
./scripts/build-app.sh
listing() { for d in "$clips" ${other:+"$other"}; do ls -ldT "$d" && ls -laT "$d"; done; }
before=$(listing)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
status=0
smoke=$mode
if [ "$mode" = mixed ]; then
    smoke=mixedreal
    mkdir "$out/screen" "$out/export"
    swift run make-clips "$out/screen" screen
    export VE_OTHER="$other" VE_SCREEN="$out/screen"
fi
to=$out
[ "$mode" != mixed ] || to=$out/export
VE_SMOKE="$smoke" VE_FOLDER="$clips" VE_OUT="$to" VE_LIMIT="${LIMIT:-8}" VE_TIMEOUT="$patience" \
    VE_REPORT="${PLAYBACK_REPORT:-$PWD/.build/playback-report.md}" \
    "$APP/Contents/MacOS/VideoEdit" -ApplePersistenceIgnoreState YES || status=$?
if [ "$mode" = colour ] && [ "$status" -eq 0 ]; then
    PYTHONDONTWRITEBYTECODE=1 "$python" scripts/colour-compare.py "$out/frames.tsv" || status=$?
fi
if [ "$mode" = loudness ] && [ "$status" -eq 0 ]; then
    value() { sed -n "s/^$1=//p" "$out/expected.txt"; }
    # Integrated loudness and true peak of a file, or of a stretch of it.
    r128() {
        ffmpeg -hide_banner -nostdin "$@" -map 0:a:0 -af ebur128=peak=true -f null - 2>&1 |
            awk '/Summary:/ { s = 1 } s && $1 == "I:" { i = $2 } s && $1 == "Peak:" { p = $2 } END { print i, p }'
    }
    file=$(value file)
    set -- $(r128 -i "$file")
    echo "check-real: ffmpeg measures the file: $1 LUFS, true peak $2 dBTP (expected $(value expected) LUFS,"
    echo "check-real: target $(value target) LUFS, limit $(value peak) dBTP, scenes at the largest gain: $(value held))"
    sed -n 's/^scene=//p' "$out/expected.txt" | while read -r from long wanted _; do
        set -- $(r128 -ss "$from" -t "$long" -i "$file")
        echo "check-real: scene at $from s: ffmpeg $1 LUFS, $2 dBTP in the file (its own gain and the film's give $wanted LUFS before fades and limiter)"
    done
    set -- $(r128 -i "$file")
    awk -v i="$1" -v p="$2" -v target="$(value target)" -v limit="$(value peak)" \
        -v expected="$(value expected)" 'BEGIN {
        # Only a film the app found silent may miss the target: it is left as it is.
        if (expected <= -200) { print "check-real: the film is silent, nothing to level"; exit 0 }
        bad = 0
        if (i == "" || p == "") { print "check-real: FAILED, ffmpeg gave no measurement"; bad = 1 }
        if (p > limit) { print "check-real: FAILED, the true peak is over the limit"; bad = 1 }
        if (i - target > 0.5 || target - i > 0.5) { print "check-real: FAILED, not within 0.5 LU of the target"; bad = 1 }
        if (i - expected > 0.7 || expected - i > 0.7) { print "check-real: FAILED, not what the app expected"; bad = 1 }
        exit bad }' || status=1
fi
[ "$(listing)" = "$before" ] || { echo "check-real: FAILED, the listing of $clips ${other:-} changed"; exit 1; }
echo "check-real: the listing of the folders is unchanged"
[ "$status" -eq 0 ] || { echo "check-real: FAILED (exit $status)"; exit 1; }
echo "check-real: OK"
