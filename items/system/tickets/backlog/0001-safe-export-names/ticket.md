# 0001 — An export name cannot leave its folder

Summary: An export name such as `..` or one with a slash is refused, and cleaning up after a render can only delete the chunk folder of that render.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today an export named `..` passes validation. After a render in chunks (film longer than 2 minutes) the cleanup deletes the whole work folder: preview copies, timeline file and the new film. The render still reports success. Reproduced on 28 December 2026 on commit c76623b. A name with an apostrophe breaks the Render button of the Film tab, because the name is put into a JavaScript string inside an HTML attribute.

After this ticket the validator, `export add` and the server refuse a name that is empty, is `.` or `..`, or holds a path separator or a control character. The cleanup checks that the folder it deletes lies directly in `<work>/chunks/`. The page handles every allowed name.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests: a chunked render of an export named `..` keeps every file in the work folder; validator and `export add` refuse the bad names — proves: the work folder survives
3. Add one name rule and use it in the validator, the command and the server — proves: bad names are refused everywhere
4. Guard the deletion of the chunk folder by its resolved path, independent of the name rule — proves: a second defence for a file written by hand
5. Make the page pass names as data and not inside inline script; test the Render button with `sunday's` in the existing node harness — proves: allowed names work on the page
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_export_names
.venv/bin/python -m unittest tests.test_export_resume
.venv/bin/python -m unittest tests.test_timeline_rules
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
