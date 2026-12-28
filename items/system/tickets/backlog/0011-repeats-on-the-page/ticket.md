# 0011 — Accept or refuse proposed cuts on the page

Summary: The Film tab shows the proposed cuts with both takes next to each other; the user plays them and accepts or refuses each one.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

Each proposal shows the words of both takes, a still, and a button that plays each take from the preview copy. Accept, refuse and undo work without a reload, and the film length is updated.

## Blocked by

- 0010-find-repeats — Find repeated sentences and self-corrections (needs the stored proposals)
- 0003-no-overwritten-edits — Page and terminal cannot overwrite each other's edits (page and terminal both change proposals and film)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start; write down purpose, device and states of the new card
2. Send the proposals with the film to the page and show them — proves: the list matches the command line
3. Play each take — proves: the user can judge by ear
4. Accept, refuse and undo on the page — proves: the film changes once and can go back
5. Browser test: open, play, accept one, refuse one, undo, at 1440 and 800 pixels width, without console errors — proves: the whole visit works
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_server_repeats
.venv/bin/python -m unittest tests.test_page_repeats
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.

HUMAN CHECK
- Whether both takes are easy to compare. Look at the screenshots of the browser test.
