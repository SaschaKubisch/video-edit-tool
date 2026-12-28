# 0016 — Trims typed in Select & Order reach the film

Summary: The start and end trims typed in the tab Select & Order are used when the film is assembled.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today the page saves these trims in project.json, and assembling the film ignores them: the function that applies them has no caller outside the tests. Seen in the end-to-end test of 28 December 2026 on commit c76623b: 3 seconds typed, scene start unchanged. The order of the clips is used.

## Blocked by

- 0004-match-keeps-settings — Running match again keeps the work folder and the selection (both change how selection and trims are stored)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write a failing test: trims saved on the page change the first and last frame of the assembled scenes — proves: the defect
3. Apply the trims together with the clap and the steady scenes; the narrower limit wins — proves: a typed trim never lets camera movement back in
4. Say on the page and in the output which trims were used, and warn when a trim removes a whole scene — proves: no silent loss
5. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_project
.venv/bin/python -m unittest tests.test_assemble
.venv/bin/python -m unittest tests.test_server_timeline
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
