# 0028 — Finish one real film

Summary: The user makes a film of two to five minutes from their own recordings, from folder to export. What is missing is written down.
Parent: context/swift-app.md
Kind: feat

## Type

HITL — the user edits the film and judges it

## What to build

The user picks a folder from the drive and makes a film with the app alone. The session prepares the app, stays available, and records every problem with the step at which it appeared. Each problem becomes a ticket or is recorded as accepted by the user.

## Invariants this touches

- I1 originals are never written, checked by the before and after listing of the folder

## Steps

1. Build the release app, list the source folder with sizes and dates, and measure free space — proves: the start state is known
2. The user makes and exports the film; problems are noted as they appear — proves: a film can be finished in the app
3. List the source folder again and compare — proves: no original changed
4. Write the report with times, late frames, problems and the user's verdict — proves: the state of step 2 is recorded

## Completion conditions

Every command exits 0.

```
swift test --package-path app
app/scripts/check-originals.sh compare
test -s items/system/reports/0028-real-film.md
```

NOT CHECKED
- None.

HUMAN CHECK
- The finished film, watched to the end by the user.

## Blocked by

- 0019-app-open-folder — Open a folder (needs the document, the clip reader and the window)
- 0020-app-smooth-playback — Play a cut smoothly (needs the composition the viewer plays)
- 0021-app-full-width-export — Export at full width (needs the frame-by-frame export)
- 0022-app-match-sound — Match the sound (needs the matched sound of each clip)
- 0023-app-save-relink — Save and find moved clips (needs a film that can be reopened)
- 0024-app-edit-by-hand — Edit by hand (needs the edit operations)
- 0025-app-colour-per-clip — Colours per clip (needs the look)
- 0026-app-sound-levels — Sound levels and fades (needs even loudness)
- 0027-app-screen-recordings — Screen recordings (needs mixed clips)
- 0029-app-rare-failures — Find two rare failures (needs a dependable export)
- 0030-app-pair-by-sound — Pair by sound (needs the right recordings)
- 0031-app-freeze-between-formats — No freeze between camera clips and other files (needs right pictures in the export)
- 0032-app-recover-when-stuck — Playback and export recover or say so (needs an export that does not hang)

## Out of scope for this slice

The chat and the agent: step 3.
