# 0027 — Screen recordings in the same film

Summary: A recording with another size or frame rate goes into a film with camera clips. It keeps its colours and its speed.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

The recording checked on 23 December 2026 was H.264, 3440x1440, 60 frames per second, in normal video colours. The app brings it to the film's frame rate without changing its speed. It uses its own sound when there is no separate recording. Fit or fill is set per clip, and a small picture is enlarged only when the user asks.

## Invariants this touches

- I2 one composition plays and exports, checked by `--filter MixedClipTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Put clips of 25, 29.97 and 60 frames per second into one film and check frame times and sound — proves: speed and step are kept
3. Fit, fill and enlarge per clip, the same in viewer and export — proves: I2
4. Export a film of a camera clip and a screen recording through the window — proves: the whole flow
5. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter MixedClipTests
swift test --package-path app
app/scripts/smoke.sh mixed
```

NOT CHECKED
- Recordings with a varying frame rate, unless a sample is available.

HUMAN CHECK
- Read small text in an exported screen recording.

## Settled decisions

- 1 January 2027, the user: with nothing set, an ultrawide recording is shown whole with bars, at its own size. A recording smaller than the film is not enlarged, so a 3440x1440 recording has bars on all four sides. Fill is chosen per clip.

## Blocked by

- 0020-app-smooth-playback — Play a cut smoothly (needs the composition the viewer plays)
- 0021-app-full-width-export — Export at full width (needs the frame-by-frame export)

## Out of scope for this slice

Zooming into parts of the screen.
