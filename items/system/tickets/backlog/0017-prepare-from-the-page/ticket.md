# 0017 — Make preview copies and run the analysis from the page

Summary: After matching, one button on the page makes the preview copies and finds claps and steady scenes. The terminal is no longer needed between Match and the film.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

Today the page goes from Match to Film, but Assemble works only after `convert` and `analyse` were run in the terminal. The page does not offer them.

## Blocked by

- 0007-report-failed-analysis — A clip that could not be read completely is reported (the page shows its list of failed clips)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start; write down purpose, device and states of the new step
2. Run both commands as one job of the server with progress, and refuse a second job at the same time — proves: one job runs
3. Show progress, the finished clips and the failed clips with their reason — proves: the user knows what is missing
4. Browser test: match, prepare, assemble, at 1440 and 800 pixels width — proves: a film is made without the terminal
5. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_server_prepare
.venv/bin/python -m unittest tests.test_page_prepare
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.

HUMAN CHECK
- The texts on the new step, on the screenshots of the browser test.
