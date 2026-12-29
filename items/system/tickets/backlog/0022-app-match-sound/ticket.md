# 0022 — Match the sound

Summary: Each clip gets its Zoom recording and the time offset between them. The user can correct the offset by hand.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

After a folder is opened, the app pairs clips and WAV files and measures the offset. The rule and the sign are those of the Python tool: offset is audio time minus video time. A WAV may carry the clip's own name, as in `Recordings_261003`, or a Zoom name. A clip without a match is named and keeps its camera sound. A failed measurement is shown as failed, never as an offset of 0. The user picks another WAV or types an offset; both are kept when matching runs again.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I3 every change goes through an edit operation, checked by `--filter MatchTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Pair files and measure the offset on generated sound with known offsets, positive and negative — proves: the sign and the value
3. Show the match, the offset and the certainty per clip, and play the film with the matched sound — proves: the sound follows the picture
4. Correct by hand and match again without losing the correction — proves: hand settings survive
5. Compare with the offsets the Python tool finds on the same real clips and record the differences — proves: the results agree within one frame
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter MatchTests
swift test --package-path app --filter OriginalsTests
swift test --package-path app
app/scripts/check-real.sh match
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- Clock drift over long clips.

HUMAN CHECK
- Listen to three real clips: sound and picture are in step.

## Blocked by

- 0019-app-open-folder — Open a folder (needs the document, the clip reader and the window)

## Out of scope for this slice

Finding claps and cutting them away: step 4.
