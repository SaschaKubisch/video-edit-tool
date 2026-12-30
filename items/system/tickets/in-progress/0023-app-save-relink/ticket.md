# 0023 — Save the film and find moved clips

Summary: A film is saved and opened again unchanged. When its clips have moved, the user points to a folder and the app finds them.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

The film is one document file with standard Mac saving, autosave and versions. It stores choices, not computed values, and holds a format version. Opening a film whose clips are gone lists them. The user picks a folder; the app matches by name and checks length and size before it accepts a file. The film stays editable while clips are missing. Saving into a folder that holds originals is refused, with folder names compared the way macOS does, so `card` and `Card` are the same.

## Invariants this touches

- I1 originals are never written, checked by `--filter OriginalsTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Save and reopen a film with every field — proves: nothing is lost
3. List missing clips and find them in another folder; refuse a file with the right name and another length — proves: moved clips are found, wrong ones are not
4. Refuse saving next to originals, also through links and other upper and lower case — proves: I1
5. Drive the window once: save, move the clips, reopen, find them — proves: the whole flow
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter DocumentTests
swift test --package-path app --filter RelinkTests
swift test --package-path app --filter OriginalsTests
swift test --package-path app
app/scripts/smoke.sh relink
```

NOT CHECKED
- Opening the Python tool's `timeline.json`.

## Blocked by

- 0019-app-open-folder — Open a folder (needs the document, the clip reader and the window)

## Out of scope for this slice

Sharing films between Macs.
