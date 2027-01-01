# 0029 — Find two rare failures

Summary: An export once stopped one frame short and a good clip once did not open. Find the cause of each and remove it.
Parent: context/swift-app.md
Kind: fix

## Type

AFK

## What was seen

On 30 December 2026, commit 0ff8e96, with a system load between 60 and 140:

- `whereTheRecordingDoesNotReachThereIsSilence` failed once with "The export has 47 frames, the film 48." Eight repeats passed. The frame count in `Engine/Export.swift` stopped the export, so no incomplete film was left. The loop there passes over a sample without a picture without a word.
- `check-real.sh open` on `Recordings_261219` failed once: `A016_03021605_C046.braw` was read for the clip list, then did not open in the viewer ("The file cannot be read and may be damaged or incomplete."). Three repeats passed. The system's error code is kept in `failureDetail`, but the check does not print it.

The cause of both is unknown.

## What to build

The cause of each failure, shown by a run that brings it back, and a fix of that cause. The checks print the system's error and codes when a clip does not open. The message for a clip that was readable before does not say it is damaged.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I2 the viewer and the export use the same composition, checked by `--filter SameFrameTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Print the system's error, its codes and what the reader returned for each frame that is missing — proves: the next failure names itself
3. Repeat both under load until they fail, and record how often — proves: the failure is real and its rate is known
4. Fix the cause with a test that fails without the fix — proves: the cause was the right one
5. Repeat the same number of runs under the same load — proves: the failure is gone
6. Run every completion condition — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app
swift test --package-path app --filter ExportTests
swift test --package-path app --filter SameFrameTests
app/scripts/smoke.sh
app/scripts/check-real.sh open
app/scripts/check-real.sh export
```

DRIVE CHECK: run the last two with `BRAW_CLIPS` set to a folder of real clips. Without it they exit 2.

A failure that does not come back is reported as not found, with the number of runs and the load. The frame count of the export stays as strict as it is. A second try is no fix unless the cause is shown to pass by itself, and then the ticket says so.

## Blocked by

- 0021-app-full-width-export — Export at full width

## Out of scope for this slice

Dropped frames during playback of 29.97 clips.

## Added on 1 January 2027

The user decided that a third failure, found while this ticket was worked, is fixed here. The sections above stay as they are.

Seen: in 1 of 11 runs of `check-real.sh open` on `Recordings_261219`, at commit a2be85f, the app crashed (exit 134, `NSInternalInconsistencyException`): AVKit's `AVPlayerController` failed to stop watching the player while it was being released. The viewer made a new player view at every change of clip.

Step 7. Reproduce the crash with many clip changes on generated clips, fix the cause, and show the same run without the crash — proves: changing clips does not crash the app

Its check, beside the completion conditions above:

```
app/scripts/smoke.sh switching
```

## Found on the clip that did not open

The fix is a second load, for the error -16504 only. The cause passes by itself: Blackmagic's format reader rejects a new connection just after the last one closed, and in the measured failures the next try opened the clip (8 of 8). Whether the failure of 30 December was this one is not shown: its code was not kept.
