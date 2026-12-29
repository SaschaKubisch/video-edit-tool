# 0021 — Export at full width

Summary: The film is exported at its full frame size, with every frame and with sound. Clips with 16 sound channels export too.
Parent: context/swift-app.md
Kind: feat

## Type

AFK, after the open decision below is answered

## What to build

Today the test app uses Apple's export preset, which shrinks 4096 pixels to 3840 and fails with camera sound of 16 channels. This ticket writes the film frame by frame with a reader and a writer. A new film is 3840x2160 (settled on 29 December 2026); 4096x2160 can be chosen per film. The export is a sheet with size, file name, progress and cancel. It writes to a temporary name and renames at the end, checks the free space first, and refuses a target inside a folder with originals.

## Invariants this touches

- I1 originals are never written, checked by `--filter ExportTests`
- I2 one composition plays and exports, checked by `--filter SameFrameTests`: a frame from the export equals the same frame from the viewer's composition

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Export generated clips at 3840x2160 and 4096x2160, H.264 at about 45 Mbit/s with AAC sound — proves: size and frame count
3. Mix camera sound of any channel count to stereo — proves: the 16-channel sample exports
4. Find why a cut of two one-frame clips exported one frame, and cover it with a test — proves: no frame is lost at the end
5. Add the export sheet with progress, cancel, free-space check and the refusal of source folders — proves: a stopped export leaves no broken film
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter ExportTests
swift test --package-path app --filter SameFrameTests
swift test --package-path app
app/scripts/check-real.sh export
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- ProRes export: not in step 2.

HUMAN CHECK
- Play an exported film to the end in QuickTime.

## Open decisions

- How a 4096 pixel wide clip goes into a 3840x2160 film: the whole picture scaled down with thin black bars, or the sides cropped so that it fills the frame.
- The frame rate of a new film. The camera clips tested are 29.97; three finished films checked are 25.

## Blocked by

- 0019-app-open-folder — Open a folder (needs the document, the clip reader and the window)

## Out of scope for this slice

Loudness, fades, LUT choice, subtitles.
