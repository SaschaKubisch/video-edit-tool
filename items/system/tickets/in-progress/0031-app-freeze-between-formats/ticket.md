# 0031 — No freeze where camera clips and other files alternate

Summary: In a film that alternates .braw clips with a .mov, the third return to the .mov stands still for its whole length. Find the cause and remove it.
Parent: context/swift-app.md
Kind: fix

## Type

AFK

## What was seen

On 2 January 2027, `check-real.sh playback` with `BRAW_CLIPS=/Volumes/Untitled/Recordings_261207`, film "both sizes in turn": six pieces of 125 frames at 25 fps, .braw (4096x2160) and `Pizza Cappriciosa.mov` (H.264, 1080x1920) in turn.

| Commit | Pictures not shown | Longest picture on screen |
|---|---|---|
| 486de00, swift-app after ticket 0025 | 500 to 649, 150 of 749 | 6.0 s |
| 0c2babd, branch of 0027 | 121 of 749 | 4.9 s |
| b8f16cd, branch of 0026 | 500 to 620, 121 of 749 | 4.9 s |

- The same .mov pieces one after the other, without .braw between them, play without a loss.
- The .braw clips alone play without a loss.
- After jumps in that film 13 of 200 pictures are missing.
- The check exits 0 all the same: it only asks that some pictures arrived.

The cause is unknown. Whether the export is right at these places is not known either.

## What to build

The cause, shown by a run that brings it back, and a fix of that cause in the one composition that the viewer and the export share. The playback check fails when pictures are missing or one stands still.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I2 the viewer and the export use the same composition, checked by `--filter SameFrameTests`

## Steps

1. Confirm the baseline: the tests and the playback check, with its result recorded — proves: the freeze is there before the change
2. Make the playback check fail when a picture is dropped away from a start or a cut, or one stays on screen for more than half a second while playing — proves: the check can see the fault; it fails now
3. Find which clips, formats and orders bring the freeze, and whether the export of the same film has the right picture at every frame — proves: the size of the fault is known
4. Fix the cause, with a test on generated clips that fails without the fix where the fault can be shown without a window — proves: the cause was the right one
5. Run the film five times — proves: the freeze is gone, not rare
6. Run every completion condition — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app
swift test --package-path app --filter SameFrameTests
app/scripts/smoke.sh
app/scripts/check-real.sh playback
app/scripts/check-real.sh export
app/scripts/check-real.sh mixed
```

DRIVE CHECK: `playback` and `export` with `BRAW_CLIPS=/Volumes/Untitled/Recordings_261207`; `mixed` with `BRAW_CLIPS=/Volumes/Untitled/Recordings_261219 MIXED_CLIPS=/Volumes/Untitled/Recordings_261212`. The drive is only read.

The limits of step 2 are not widened to make a run pass. If a dropped picture comes from the load of the Mac, the report shows it with a repeat at a lower load.

## Blocked by

- 0026-app-sound-levels — Sound levels and fades: the work starts on its branch, which holds the newest composition

## Out of scope for this slice

Uneven picture times of 25 fps on a 60 Hz screen.
