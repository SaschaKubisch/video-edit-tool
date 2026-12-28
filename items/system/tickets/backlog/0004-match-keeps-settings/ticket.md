# 0004 — Running match again keeps the work folder and the selection

Summary: Matching the clips again keeps the work folder, and keeps the selection and trims of clips that are still there.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today `match` in the terminal and on the page builds a new project and drops `work_dir`, `selection` and `selection_trims`. Reproduced on commit c76623b.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests for the command and the page: match twice, with a clip added in between — proves: the defect
3. Carry over the work folder, and the selection and trims by clip path instead of by position — proves: settings survive and point at the right clips
4. Say in the output what was kept and what was dropped — proves: no silent loss
5. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_project
.venv/bin/python -m unittest tests.test_matcher
.venv/bin/python -m unittest tests.test_server_timeline
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
