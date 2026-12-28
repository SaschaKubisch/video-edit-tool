# 0007 — A clip that could not be read completely is reported

Summary: When a video or sound file breaks off while it is analysed, the tool names the clip and does not treat the part it could read as the whole.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today `convert` ends with success and says 'already have a current preview copy and are skipped' for files it cannot read, such as .mp4; no copy exists, and `assemble` fails later. The search for steady scenes returns a result when ffmpeg ends with an error after some frames (reproduced on commit c76623b with a stand-in for ffmpeg). By reading the code: one unreadable file ends the whole search for claps, and a failed offset measurement is stored as an offset of 0 with only a printed warning.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests for a file type that convert cannot read, a file that breaks off, an unreadable file among good ones, and a failed offset — proves: the defects
3. Raise an error when the decoder ends with an error or delivers clearly fewer frames than the clip has — proves: no partial result
4. Go on with the other clips, list the failed ones in the report and end with a non-zero exit — proves: one bad file does not stop the rest
5. Mark a failed offset for review on the page and in the report — proves: 0 is not taken for a measurement
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_stable_video
.venv/bin/python -m unittest tests.test_clap_project
.venv/bin/python -m unittest tests.test_matcher
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
