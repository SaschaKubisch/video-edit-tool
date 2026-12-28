# 0002 — Trimming a scene keeps subtitles written by hand

Summary: When a scene is trimmed or cut, subtitles typed by hand stay with their picture. Only the ones made from the scene's text box are made again.
Parent: context/video-editor.md
Kind: fix

## Type

AFK

## What to build

Today `regenerate_scene` in words.py keeps only the cues of other scenes. When a scene has untouched text-box cues and a cue added by hand, trimming the scene deletes the hand-made cue without a note. Reproduced on commit c76623b with `trim_out` and with `scenes cut` at the end of a scene.

## Blocked by

Nothing — can start now.

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write failing tests for a scene with both kinds of cue: trim at the start, trim at the end, cut at an end — proves: the defect
3. Replace only the generated, unlocked cues when a trim makes them again; move and clip the others with the picture — proves: hand-made cues stay
4. Name every cue that a trim or cut removes or shortens in the notes of the command and on the page — proves: no silent loss
5. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_words_film
.venv/bin/python -m unittest tests.test_scene_edit
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- None.
