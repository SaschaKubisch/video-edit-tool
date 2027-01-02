#!/bin/sh
# Tests check-originals.sh on temporary folders, with a record of their own: the real record
# and the drive are not touched. Exit 0 means every check passed.
set -u
script=$(cd "$(dirname "$0")" && pwd)/check-originals.sh
work=$(mktemp -d)
trap 'chmod -R u+rwx "$work"; rm -rf "$work"' EXIT
export ORIGINALS_RECORD="$work/record.json"
clips="$work/Aufnahmen März"
failed=0
newline='
'

# expect NAME EXIT TEXT COMMAND...: the command exits with EXIT and prints TEXT.
expect() {
    name=$1 want=$2 text=$3
    shift 3
    out=$("$@" 2>&1)
    got=$?
    if [ "$got" = "$want" ] && printf '%s' "$out" | grep -qF -- "$text"; then
        echo "ok   $name"
    else
        echo "FAIL $name: exit $got (wanted $want), wanted \"$text\" in:"
        printf '%s\n' "$out"
        failed=1
    fi
}

# A new folder of originals and its record.
fresh() {
    rm -rf "$clips" "$ORIGINALS_RECORD"
    mkdir -p "$clips/Tag 1"
    echo one >"$clips/a b.braw"
    echo two >"$clips/Tag 1/Küche.wav"
    echo three >"$clips/line${newline}break.braw"
    echo finder >"$clips/.DS_Store"
    touch -t 202601010000 "$clips/a b.braw" "$clips/Tag 1/Küche.wav" "$clips/line${newline}break.braw"
    "$script" list "$clips" >/dev/null || { echo "FAIL list before a case"; failed=1; }
}

expect "compare without a record fails" 1 "No record" "$script" compare

fresh
listing() { find "$clips" -exec stat -f '%z %m %N' {} +; }
before=$(listing)
expect "an unchanged folder passes" 0 "Unchanged: 3 files" "$script" compare
"$script" list "$clips" --again >/dev/null
expect "list and compare only read the folder" 0 "same" sh -c '[ "$1" = "$2" ] && echo same' - "$before" "$(listing)"
expect "a second list is refused" 1 "--again" "$script" list "$clips"
echo new >"$clips/new.braw"
expect "a refused list keeps the first record" 1 "added: new.braw" "$script" compare
expect "list --again records anew" 0 "Recorded 4 files" "$script" list "$clips" --again
expect "the new record passes" 0 "Unchanged: 4 files" "$script" compare

fresh
echo new >"$clips/Tag 1/neu ü.braw"
expect "an added file fails" 1 "added: Tag 1/neu ü.braw" "$script" compare

fresh
rm "$clips/a b.braw"
expect "a removed file fails" 1 "removed: a b.braw" "$script" compare

fresh
echo longer >"$clips/Tag 1/Küche.wav"
touch -t 202601010000 "$clips/Tag 1/Küche.wav"
expect "a resized file with the old time fails" 1 "changed: Tag 1/Küche.wav" "$script" compare

fresh
echo TWO >"$clips/Tag 1/Küche.wav"
expect "a same-size newer file fails" 1 "changed: Tag 1/Küche.wav" "$script" compare

fresh
rm "$clips/line${newline}break.braw"
expect "a name with a line break is named on one line" 1 "removed: 'line\\nbreak.braw'" "$script" compare

fresh
echo finder-was-here >"$clips/.DS_Store"
echo fork >"$clips/._a b.braw"
mkdir "$clips/.Spotlight-V100"
echo index >"$clips/.Spotlight-V100/store"
expect "a changed .DS_Store passes with a note" 0 "note, written by macOS, changed: .DS_Store" "$script" compare
expect "a new ._ file passes with a note" 0 "note, written by macOS, added: ._a b.braw" "$script" compare
chmod 000 "$clips/.Spotlight-V100"
expect "a macOS folder that may not be read passes with a note" 0 "note, not read" "$script" compare
chmod 755 "$clips/.Spotlight-V100"

fresh
chmod 000 "$clips/Tag 1"
expect "a folder that may not be read fails" 1 "Could not read" "$script" compare
chmod 755 "$clips/Tag 1"

fresh
mv "$clips" "$work/unplugged"
expect "a missing folder fails" 1 "Folder not found" "$script" compare
expect "list of a missing folder fails" 1 "Folder not found" "$script" list "$clips" --again
mv "$work/unplugged" "$clips"
expect "a failed list keeps the record" 0 "Unchanged" "$script" compare

fresh
: >"$ORIGINALS_RECORD"
expect "an empty record fails" 1 "empty or damaged" "$script" compare
printf '{"folder": "%s", "recorded": "x", "files": {}}' "$clips" >"$ORIGINALS_RECORD"
expect "a record without files fails" 1 "empty or damaged" "$script" compare

rm -f "$ORIGINALS_RECORD"
mkdir "$work/bare"
echo finder >"$work/bare/.DS_Store"
expect "a folder without files is not recorded" 1 "No files" "$script" list "$work/bare"
expect "and leaves no record" 1 "No record" "$script" compare

fresh
rm "$ORIGINALS_RECORD"
expect "a record inside the folder is refused" 1 "inside the folder" \
    env ORIGINALS_RECORD="$clips/record.json" "$script" list "$clips"

[ "$failed" = 0 ] && echo "check-originals-test: OK" || echo "check-originals-test: FAILED"
exit "$failed"
