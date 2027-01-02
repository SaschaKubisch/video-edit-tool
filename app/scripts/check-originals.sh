#!/bin/sh
# Proves that the originals were not written:
#   check-originals.sh list FOLDER [--again]   records every file below FOLDER
#   check-originals.sh compare                 lists the same folder again
# compare exits 0 only if no file was added, removed or changed (size, modification time);
# else it exits 1 and names each file. Files that macOS writes by itself do not count, and
# are printed as notes. The folder is only read.
# The record is app/.originals.json (ignored by git, kept by "swift package clean");
# ORIGINALS_RECORD names another. list keeps a record that is there unless given --again.
set -eu
record=${ORIGINALS_RECORD:-$(cd "$(dirname "$0")/.." && pwd)/.originals.json}
exec /usr/bin/env python3 -I -X utf8 - "$record" "$@" <<'PY'
import json, os, sys, time

MACOS = {".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes"}
USAGE = "usage: check-originals.sh list FOLDER [--again] | compare"


def fail(text):
    print("check-originals: FAILED, " + text)
    sys.exit(1)


def by_macos(path):
    return any(part in MACOS or part.startswith("._") for part in path.split(os.sep))


def shown(path):
    # One file a line, also for a name with a line break.
    return path if path.isprintable() else repr(path)


def listing(folder):
    if not os.path.isdir(folder):
        fail("Folder not found: %s (is the drive plugged in?)" % shown(folder))
    files, unread = {}, []

    def refused(error):
        path = os.path.relpath(error.filename, folder)
        if path == "." or not by_macos(path):
            fail("Could not read %s: %s" % (shown(error.filename), error.strerror))
        print("note, not read (%s): %s" % (error.strerror, shown(path)))
        unread.append(path)

    for root, folders, names in os.walk(folder, onerror=refused):
        links = [name for name in folders if os.path.islink(os.path.join(root, name))]
        for name in names + links:
            full = os.path.join(root, name)
            try:
                info = os.lstat(full)
            except OSError as error:
                refused(error)
                continue
            files[os.path.relpath(full, folder)] = [info.st_size, info.st_mtime_ns]
    return files, unread


def originals(files):
    return sum(not by_macos(path) for path in files)


def main(record, args):
    if args[:1] == ["list"]:
        again = "--again" in args
        rest = [a for a in args[1:] if a != "--again"]
        if len(rest) != 1:
            fail(USAGE)
        folder = os.path.abspath(rest[0])
        if os.path.exists(record) and not again:
            fail("there is a record already: %s. It is the proof; --again replaces it." % record)
        if os.path.realpath(record).startswith(os.path.join(os.path.realpath(folder), "")):
            fail("the record would be inside the folder: %s" % record)
        files = listing(folder)[0]
        if not originals(files):
            fail("No files below %s: nothing was recorded." % shown(folder))
        os.makedirs(os.path.dirname(os.path.abspath(record)), exist_ok=True)
        with open(record + ".new", "w") as out:
            json.dump({"folder": folder, "recorded": time.strftime("%Y-%m-%d %H:%M:%S"),
                       "files": files}, out, indent=1)
        os.replace(record + ".new", record)
        print("Recorded %d files below %s in %s" % (originals(files), shown(folder), record))
    elif args == ["compare"]:
        if not os.path.exists(record):
            fail("No record at %s: run check-originals.sh list FOLDER first." % record)
        try:
            with open(record) as source:
                saved = json.load(source)
            folder, recorded, before = saved["folder"], saved["recorded"], saved["files"]
            if not originals(before):
                raise ValueError
        except (ValueError, KeyError, TypeError, AttributeError):
            fail("the record is empty or damaged: %s" % record)
        now, unread = listing(folder)
        differences = 0
        for path in sorted(set(before) | set(now)):
            if before.get(path) == now.get(path):
                continue
            # What could not be read is not "removed".
            if any(path.startswith(part + os.sep) for part in unread):
                continue
            kind = "added" if path not in before else "removed" if path not in now else "changed"
            if by_macos(path):
                print("note, written by macOS, %s: %s" % (kind, shown(path)))
            else:
                print("%s: %s" % (kind, shown(path)))
                differences += 1
        if differences:
            fail("%d files differ from the record of %s, folder %s" % (differences, recorded, shown(folder)))
        print("Unchanged: %d files below %s, as recorded %s" % (originals(now), shown(folder), recorded))
    else:
        fail(USAGE)


main(sys.argv[1], sys.argv[2:])
PY
