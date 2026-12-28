# 0008 — Each clip has its own base look

Summary: The LUT that converts a clip to normal video colours belongs to the clip and not to the film, so camera clips and screen recordings can be in one film.
Parent: context/video-editor.md
Kind: refactor

## Type

AFK

## What to build

Today `look.base` is one LUT for the whole film. A screen recording is already in Rec.709 (normal video colours), so the Blackmagic LUT would change its colours. After this ticket each source names its base look, or none. The creative LUT is applied to camera clips only unless the film says otherwise. Films made before open unchanged and render the same picture.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Record the frames that an existing film renders today, as the reference — proves: a later step changed nothing
3. Add the base look per source to the timeline format, with a conversion for old files — proves: old films open
4. Use it in convert, preview, final render and stills, and in the keys that decide whether a finished part is reused — proves: a film with two kinds of source shows both correctly
5. Compare with the reference frames — proves: old films look the same
6. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_look
.venv/bin/python -m unittest tests.test_lut
.venv/bin/python -m unittest tests.test_timeline_format
.venv/bin/python -m unittest tests.test_chunks
.venv/bin/python -m unittest tests.test_look_per_source
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
