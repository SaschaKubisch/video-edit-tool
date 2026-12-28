# 0012 — Show an image or a clip over the film

Summary: For a time span the film shows an image or a clip full frame, or beside the camera picture, while the sound goes on.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

Today a film has one picture at a time and only titles above it. After this ticket the timeline file has inserts: a file, a start and an end tied to a scene, and a layout (full frame, or beside the camera picture). Preview and final render show the same. An insert moves with its scene when the scene is trimmed or moved. Subtitles stay above it. Shorts and the Shotcut project leave inserts out and say so.

## Blocked by

- 0002-trim-keeps-hand-subtitles — Trimming a scene keeps subtitles written by hand (inserts follow a trim by the same rule as subtitles)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Add inserts to the timeline format and the validator — proves: a missing file or a span outside the scene is refused
3. Draw images full frame in preview and final render, and put file and times into the keys for reused parts — proves: a changed image is drawn again
4. Add the layout beside the camera picture, and clips as inserts — proves: both layouts work
5. Move, trim and cut inserts with their scene — proves: they stay with the words
6. Commands to add, change, list and remove an insert, described in CLAUDE.md for requests in words — proves: it works by prompt
7. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_inserts
.venv/bin/python -m unittest tests.test_chunks
.venv/bin/python -m unittest tests.test_claude_md
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.

HUMAN CHECK
- The two layouts, on stills from the final render.

## Open decisions

- How the camera picture and the diagram share the frame, or whether diagrams are always full frame.
