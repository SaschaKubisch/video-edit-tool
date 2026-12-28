# 0018 — Small faults on the Film tab

Summary: The Film tab jumps to the right scene, fits a narrow window and says what really happened.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Seen in the end-to-end test of 28 December 2026 on commit c76623b:

- With an outdated preview, a click on a scene jumps to another scene.
- At 800 pixels width the Titles table is wider than its card.
- During the first export the card says 'No export yet'.
- The result of the automatic subtitles does not say that phrases were left out because the scene has its own text.
- Removing 'uh' leaves a comma: 'Then we, water them'.
- The page says the clips are in recording order, but it uses the chosen order.
- After a change of the subtitle form alone the preview is marked as outdated, although nothing has to be drawn again.

## Blocked by

- 0003-no-overwritten-edits — Page and terminal cannot overwrite each other's edits (both change how the page handles jobs and versions)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start; write down purpose, device and states of the tab
2. Jump by the times of the preview that is shown, not of the changed film; mark the preview as outdated only when picture or sound differ — proves: a click shows the right scene
3. Correct the messages and the filler removal — proves: the texts are true
4. Make the tables fit at 800 pixels — proves: no sideways scrolling
5. Browser test of the list above — proves: each fault is gone
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_edits
.venv/bin/python -m unittest tests.test_server_step4
.venv/bin/python -m unittest tests.test_page_film_tab
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
