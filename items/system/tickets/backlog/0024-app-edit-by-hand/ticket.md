# 0024 — Edit by hand

Summary: The user trims, splits, moves and deletes clips on the timeline, with undo and redo. The agent will later use the same operations.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

Dragging an edge trims, dragging a clip moves it, a key splits at the playhead, delete removes a clip and closes the gap. Edges snap to the playhead and to other clips; snapping can be turned off. The timeline zooms. Every action is one named undo step. Each action is an edit operation of the engine with clip ids and whole frame numbers, so step 3 can offer the same operations to the agent.

## Invariants this touches

- I3 every change goes through an edit operation, checked by `--filter EditTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Add trim, split, move and delete as engine operations that refuse invalid ranges — proves: a clip never ends before it starts or beyond its material
3. Add undo and redo, and test random sequences of operations and undos — proves: undo restores the exact film
4. Connect the timeline: dragging, snapping, zoom, keys and the menu; playback goes on from the right frame after an edit — proves: editing by hand works
5. Run every operation through the window in the smoke run — proves: hand and engine agree
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter EditTests
swift test --package-path app --filter UndoTests
swift test --package-path app
app/scripts/smoke.sh edit
```

NOT CHECKED
- Trackpad feel.

HUMAN CHECK
- Cut and rearrange five real clips: it feels direct.

## Blocked by

- 0020-app-smooth-playback — Play a cut smoothly (needs the composition the viewer plays)

## Out of scope for this slice

Subtitle and title tracks, a second picture track, the agent.
