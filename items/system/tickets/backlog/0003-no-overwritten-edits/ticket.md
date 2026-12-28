# 0003 — Page and terminal cannot overwrite each other's edits

Summary: A command that started from an older version of the timeline file is refused or repeated on the new version, and two previews in one work folder wait for each other.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today three places in main.py save the timeline file without the hash of the version they loaded. An edit saved by the page in between disappears from the film and survives only in a snapshot. Two previews in one work folder (page and terminal) use the same file names and crash each other: 5 of 5 pairs failed. Both reproduced on commit c76623b.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests: a page save between load and save of a command; two writers that take a snapshot at the same time; two previews at once — proves: the defects
3. Pass the loaded hash on every save from the command line, and end with a clear message and a non-zero exit when the file changed — proves: no lost edit
4. Hold a lock between processes for check, snapshot and save — proves: snapshot numbers and hash check are safe
5. Give the preview the same kind of lock that the render has, with a message that names the running job — proves: no crash
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_timeline_store
.venv/bin/python -m unittest tests.test_timeline_commands
.venv/bin/python -m unittest tests.test_preview_cli
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
