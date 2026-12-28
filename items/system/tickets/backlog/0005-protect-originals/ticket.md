# 0005 — The originals stay protected on a Mac disk, also from rename

Summary: The check that no file is written into a folder of originals also works when upper and lower case differ, and `rename` can always be undone.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today `card/work` is accepted although `Card` holds the originals and both names are the same folder on macOS. The old `rename` command changes original files. It writes its log last, so a stop half way leaves renamed files and no record; a second run overwrites the log. Reproduced on commit c76623b.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests: a folder name in another case; a missing sound file half way through a rename; two renames and then undo — proves: the defects
3. Compare folders by the file system's own identity for the parts that exist — proves: case does not matter
4. Check all files before the first rename, write the log before the first change, keep one log per run, and take the .sidecar file along — proves: every rename can be undone
5. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_originals
.venv/bin/python -m unittest tests.test_renamer
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.

## Open decisions

- Whether `rename` stays at all. SPECS.md calls it legacy. This ticket makes it safe and does not remove it.
