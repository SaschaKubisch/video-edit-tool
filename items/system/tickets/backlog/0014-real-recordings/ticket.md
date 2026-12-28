# 0014 — Try the tool on real recordings

Summary: One short camera shoot and one short OBS recording go through the whole tool, and the measured results decide what is tuned.
Parent: context/video-editor.md
Kind: test

## Type

HITL — the user connects the drive, names two recordings and judges the result.

## What to build

The review of 28 December 2026 used generated clips, because the drive with the footage was not connected. Decoding real `.braw` files and automatic subtitles were not part of it. This ticket runs both on real material of two to five minutes and writes down: which camera movement was found or missed, which repeats were found or missed, how far word times are off, and the time each stage takes. It also repeats three results of the end-to-end test on generated clips: a knock was taken for a clap and 6.4 of 16 seconds were cut; automatic subtitles were drawn in three lines although two are the limit (with Arial instead of Inter); the finished Shotcut project was not rendered to the end by Shotcut's own renderer.

## Blocked by

- 0009-screen-recordings — A film from one OBS recording (the OBS recording needs it)
- 0010-find-repeats — Find repeated sentences and self-corrections (its results are measured here)

## Steps

1. Ask the user for the drive and the two recordings; check free space first (the internal disk had about 7 GB free on 28 December 2026) — proves: the run fits
2. Find or install a speech model with the user's agreement — proves: transcription can run
3. Run every stage and compare with the cuts the user would make — proves: numbers instead of impressions
4. Write the results into SPECS.md and a ticket for each setting that has to change — proves: the results lead to work

## Completion conditions

Every command exits 0.

```
.venv/bin/python main.py timeline validate --file <timeline of the camera film>
.venv/bin/python main.py timeline validate --file <timeline of the OBS film>
```

NOT CHECKED
- None.

HUMAN CHECK
- Both films, watched to the end.
