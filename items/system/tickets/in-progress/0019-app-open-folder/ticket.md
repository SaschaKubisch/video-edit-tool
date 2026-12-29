# 0019 — Open a folder and play a clip

Summary: Dropping a folder of recordings on the window lists its clips, names the ones that cannot be read, and plays the chosen clip. The window has its final layout.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

The user drops a folder or picks it in a dialog. The app lists every `.braw`, `.mov` and `.mp4` with name, length, size and frame rate. A clip it cannot open stays in the list with the reason. If the Blackmagic extension is missing or disabled, the app says so and names the setting that turns it on. Choosing a clip shows it in the viewer with play, pause and scrub.

The layout follows wireframe option A: clip list on the left, viewer in the middle, chat area on the right, timeline across the bottom. The chat area is empty and can be hidden. It holds no control that does nothing.

## Grey box

MODULE      Engine
INTERFACE   Film (the document: clips, segments with whole frame numbers, film size and rate) -> composition
OWNS        opening clips, frame arithmetic, building the composition
INVARIANTS  I1, I2, I3
SEAM        the engine's public interface, without a window
MAY USE     AVFoundation, Core Image, MediaToolbox, VideoToolbox
MAY NOT     import SwiftUI or AppKit, or open an original for writing

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I2 one composition plays and exports, set up here and checked in 0021

## Steps

1. Create the app as a Swift package in `app/` with an engine library, the window app and an empty test suite; carry over what is useful from the branch `spike/braw-swift` — proves: build and tests run green
2. Read a folder into the clip list, with a reason for every clip that does not open; the first open is retried once, because the first open after enabling the extension failed in the test — proves: unreadable clips are named
3. Write the design brief (purpose, device, states) and build the window: colours, type, spacing, the four areas, empty, loading and error states — proves: the layout of option A
4. Play and scrub the chosen clip in the viewer — proves: a `.braw` clip plays in the app
5. Open a folder through the running app in a smoke run and take a screenshot of each state — proves: the flow works from folder to picture

## Completion conditions

Every command exits 0.

```
swift build --package-path app
swift test --package-path app --filter FolderTests
swift test --package-path app --filter OriginalsTests
swift test --package-path app
app/scripts/smoke.sh
app/scripts/check-real.sh open
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- A sandboxed or notarised build: the app is signed for this Mac only.

HUMAN CHECK
- Drop a real folder on the window: the list is right and the picture appears.

## Blocked by

Nothing — can start now.

## Out of scope for this slice

Timeline editing, sound matching, saving, colours and export.
