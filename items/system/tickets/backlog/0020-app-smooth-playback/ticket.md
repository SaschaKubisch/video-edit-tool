# 0020 — Play a cut smoothly

Summary: Several clips on the timeline play one after the other in the viewer. The app measures dropped frames, and the result says whether preview copies are needed.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

The user adds clips to the timeline and plays the film. The timeline shows the clips, a ruler and the playhead; clicking the ruler moves the playhead. The app records which frames reached the screen and which were late. The measurement covers plain cuts, two overlapping clips and jumps, for clips of 4096x1720 and 4096x2160.

## Invariants this touches

- I2 one composition plays and exports, checked by `--filter PlaybackTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Add clips to the timeline and show them with ruler and playhead — proves: the film is visible
3. Play the film from the composition at the size of the viewer, not the full decoded size where the framework allows it — proves: cuts play in a row
4. Count shown and late frames in a real window and write the numbers to a report — proves: smoothness is measured
5. Run the measurement on real clips, also with two clips overlapping, and record the figures in the app's README; if frames are late, name the cause and stop — proves: the need for preview copies is known
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter PlaybackTests
swift test --package-path app
app/scripts/check-real.sh playback
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- Playback on another Mac.

HUMAN CHECK
- Watch 30 seconds of a cut film: no stutter at the cuts.

## Blocked by

- 0019-app-open-folder — Open a folder (needs the document, the clip reader and the window)

## Out of scope for this slice

Trimming and moving. Building preview copies: a late-frame result leads to a new ticket.
