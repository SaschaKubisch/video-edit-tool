# 0032 — Playback and export recover or say so

Summary: On a very busy Mac, playback stopped and did not go on, and an export waited for minutes without a word. Playback goes on by itself, and a stuck export stops with a clear message.
Parent: context/swift-app.md
Kind: fix

## Type

AFK

## What was seen

On 2 January 2027, while other programs kept the Mac busy. The details are in `items/system/tickets/done/0031-app-freeze-between-formats/validation/traces/`.

| What | Where | Load |
|---|---|---|
| Pictures stopped and did not come again before the end of the film, .braw clips of 4096x2160 | `check-real.sh playback`, 3 of 6 films, on the code before and after 0031 | 92 to 122 |
| 121 of 749 pictures missing, one stood for 2.7 s | `check-real.sh mixed`, second pass, with the fix of 0031 | 220 |
| The player was paused, not by the app's play button, and went on after pause and play | three traced runs of 0031 | 50 |
| An export waited more than 5 minutes in `copyNextSampleBuffer` (`Export.swift`), no error | two runs of all tests, one before and one after the first fix of 0031 | 110 to 190 |

Below a load of about 65 none of the playback runs of whole films lost a picture. The cause of each is unknown. The third may be a key press, since the Mac was in use.

## What to build

- **Playback.** When the film is meant to play and no new picture comes, the viewer goes on by itself from the place where it stands. When it cannot, it stops, and the window says so in one sentence. A pause by the user stays a pause.
- **Export.** When an export makes no progress for a set time, it ends: the reader and the writer are cancelled, the partial file is removed, and the export window says what happened and that it can be started again. A slow export that still makes progress is never ended.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`
- I2 the viewer and the export use the same composition, checked by `--filter SameFrameTests`

## Steps

1. Record why the player stops: the reason the system gives for a change of its rate, and its waiting state, in the log and in the playback check — proves: a pause, a wait and a stall can be told apart
2. Find what stops playback for good, from runs under load made by the session itself and ended by it — proves: the recovery fits the cause
3. Playback goes on by itself after a stop that the user did not ask for, with a test that fails without it — proves: the film does not stay still
4. A pause by the user, the end of the film, a seek and a film that is still being prepared start no recovery, with a test for each — proves: the recovery does not work against the user
5. An export without progress ends within the set time, with its message and without a partial file; a test with a reader that stands still fails without the change — proves: no export hangs for ever
6. An export that is slow but moving is finished, with a test — proves: a busy Mac alone ends no export
7. Run every completion condition — proves: nothing else broke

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

The limits of the playback check stay as they are. A recovery is counted and printed by the check, so that it cannot hide a loss.

## Blocked by

- 0031-app-freeze-between-formats — No freeze between camera clips and other files (needs its playback check)

## Out of scope for this slice

Playing without any loss while other programs take most of the Mac.
