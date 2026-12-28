# 0010 — Find repeated sentences and self-corrections

Summary: The tool lists places where the speaker repeats a sentence or corrects themselves, and proposes which take to cut. Nothing is cut before the user accepts.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

The transcript of a clip already holds every word with its time. Today the subtitle filter drops repeated sentences because it takes them for an error of the speech model, so the search must read the dropped phrases as well.

After this ticket `main.py repeats find` writes a list of proposals. Each has the words of both takes, their times, the reason (repeat, restart, spoken correction) and the take it would keep, by default the last. `repeats accept` and `repeats refuse` take ids. A proposal is stored by clip and clip time, so it stays right after other cuts. Accepting uses the existing scene commands, keeps a snapshot and can be undone.

## Blocked by

- 0002-trim-keeps-hand-subtitles — Trimming a scene keeps subtitles written by hand (accepting a proposal cuts scenes, which today can delete subtitles)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Write test transcripts: full repeat, restart after a few words, a spoken correction such as 'no, sorry', and an intended repetition that must be proposed with low certainty — proves: the cases are fixed before the search exists
3. Find the candidates and store them with their state — proves: proposals survive a restart
4. Accept and refuse on the command line, with a dry run — proves: only accepted proposals change the film
5. Place the cut in the silence nearest to the words and shorten the crossfade there — proves: no syllable of the removed take is heard
6. Make the language of the transcription a setting instead of always English — proves: other languages work
7. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_repeats
.venv/bin/python -m unittest tests.test_transcribe
.venv/bin/python -m unittest tests.test_scene_edit
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- How many short slips the speech model leaves out of the transcript. Ticket 0014 measures it on a real recording.

## Open decisions

- Which languages the user speaks in the recordings.
