# 0030 — Pair clips and recordings by their sound

Summary: The app compares each clip with the recordings in short pieces and pairs those whose pieces agree. An uncertain recording is played only after the user confirms it.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

Today clips and Zoom files are paired by length and order. In `Recordings_261207` that misses three recordings that belong to a clip and gives four clips a recording that is probably wrong. Pieces of 4 seconds, each compared on its own, separated the two: at least 7 of 8 pieces agreed on one offset for the correct matches looked at, at most 2 pieces for the unconfirmed ones.

The app pairs by that agreement, and the certainty it shows comes from it. A recording with the clip's own name stays with that clip.

A clip with an uncertain match plays its camera sound. Its line names the recording and says "uncertain: camera sound", and a button "Use This Recording" confirms it. The confirmation is a hand setting: it survives matching again and is saved with the film. Settled by the user on 30 December 2026.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I2 the viewer and the export use the same composition, checked by `--filter SameFrameTests`
- I3 every change goes through an edit operation, checked by `--filter MatchTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Measure the agreement of the pieces on generated sound: a right recording, a wrong one, a clip shorter than two pieces, a recording much longer than the clip — proves: the measure separates them
3. Pair by agreement and derive the limit for "uncertain" from the real folders — proves: the pairs in the table below
4. Play the camera sound for an uncertain match until it is confirmed, in the viewer and in the export, and save the confirmation — proves: a wrong recording does not enter the film unnoticed
5. Show an uncertain and a confirmed match in the smoke run with screenshots — proves: the user sees which is which
6. Run every completion condition and update the app's README — proves: nothing else broke

## Expected on the real folders

- `Recordings_261003`: the 63 pairs stay. The offsets stay within one frame, C047 excepted, which stays uncertain.
- `Recordings_261207`: C001, C002, C003, C011 and C012 keep their recordings. C023 gets ZOOM0020 (-2.07 s), C024 gets ZOOM0021 (+0.20 s), one mov file gets ZOOM0025 (+0.15 s). C026, C027, C029 and the mov file with ZOOM0023 are not shown as sure.
- The time to match each folder is recorded before and after.

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter MatchTests
swift test --package-path app --filter OriginalsTests
swift test --package-path app --filter SameFrameTests
swift test --package-path app
app/scripts/smoke.sh
app/scripts/smoke.sh relink
app/scripts/check-real.sh match
```

DRIVE CHECK: run the last command with `BRAW_CLIPS` set to `Recordings_261003` and again to `Recordings_261207`. Without it the command exits 2.

HUMAN CHECK
- Listen to C023, C047 and C058: sound and picture are in step.

## Blocked by

- 0022-app-match-sound — Match the sound
- 0023-app-save-relink — Save the film

## Out of scope for this slice

Clock drift over long clips.
