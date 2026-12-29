# 0026 — Sound levels and fades

Summary: Cuts crossfade in the sound, the film fades in and out, and its loudness is even.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

The starting values are the Python tool's: a crossfade of 0.5 s at each cut, a fade in of 1 s and a fade out of 2 s, each scene and then the film brought to -14 LUFS, true peak at most -1 dBTP, at most 12 dB of gain. The user changes them per film and the crossfade per cut. The viewer plays the same levels as the export.

## Invariants this touches

- I2 one composition plays and exports, checked by `--filter LevelTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Crossfade at cuts and fade at both ends without changing the film length — proves: picture and sound stay in step
3. Measure loudness and check the measurement against ffmpeg's on generated sound — proves: the measurement is right
4. Apply the levels in viewer and export — proves: I2
5. Show and change the values in the window — proves: the user controls them
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter FadeTests
swift test --package-path app --filter LevelTests
swift test --package-path app
app/scripts/check-real.sh loudness
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- None.

HUMAN CHECK
- Listen to a film with a loud and a quiet scene.

## Blocked by

- 0021-app-full-width-export — Export at full width (needs the frame-by-frame export)
- 0022-app-match-sound — Match the sound (needs the matched sound of each clip)

## Out of scope for this slice

Noise reduction, equaliser, music tracks.
