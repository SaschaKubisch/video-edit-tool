# 0006 — Work done by hand in Shotcut is not lost

Summary: Exporting to Shotcut again keeps a project that was edited by hand, and importing a project that is older than the film stops before it undoes later edits.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today `export-shotcut` overwrites `film.mlt` without a backup. `import-shotcut` of an older project reverts later trims and brings removed scenes back as new ones. Reproduced on commit c76623b.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests for both cases — proves: the defects
3. Record in the project which version of the timeline file it was made from, and a checksum of the exported file outside it — proves: the tool can tell an edited and an outdated project
4. Keep an edited project under a new name before writing — proves: hand work survives
5. Refuse to import an outdated project, list what would change, and offer an explicit option to import it anyway — proves: later edits survive
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_export_shotcut
.venv/bin/python -m unittest tests.test_import_shotcut
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
