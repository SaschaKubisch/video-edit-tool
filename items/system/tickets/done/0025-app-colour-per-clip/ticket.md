# 0025 — Colours per clip

Summary: The app applies the camera LUT only to clips that are camera log. The user can choose the ARRI look and one more LUT.
Parent: context/swift-app.md
Kind: feat

## Type

AFK

## What to build

In the test, a clip from the user's camera arrived as log and Blackmagic's sample arrived already converted; the LUT ruined the sample. The app reads the gamma of each clip. Log clips get the Gen 5 LUT, converted clips and screen recordings get none, and a clip whose gamma is unknown is shown as unknown and asks the user. The choice can be changed per clip. The ARRI look is one `.cube` made from the published formulas for Gen 5 Film to LogC and Resolve's file `Arri Alexa LogC to Rec709.dat`. One creative LUT can be added for the whole film.

## Invariants this touches

- I2 one composition plays and exports, checked by `--filter SameFrameTests`

## Steps

1. Confirm the baseline: build and run the tests and record the result — proves: the checks pass from the start
2. Read the gamma of a clip through the extension or the clip's metadata; stop and report if neither gives it — proves: log and converted clips are told apart
3. Apply the base look per clip and the creative LUT per film, in viewer and export — proves: I2
4. Build the ARRI look and check it against values computed from the published formulas — proves: the look is right
5. Compare frames of three real clips with the Python tool's picture — proves: the colours agree
6. Run every completion condition and update the app's README — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
swift test --package-path app --filter LookTests
swift test --package-path app --filter SameFrameTests
swift test --package-path app
app/scripts/check-real.sh colour
```

DRIVE CHECK: run with `BRAW_CLIPS` set to a folder of real clips. Without it the command exits 2 and says the drive is missing; it never passes silently.

NOT CHECKED
- Agreement with DaVinci Resolve by numbers.

HUMAN CHECK
- Compare one still with the same frame graded in Resolve.

## Blocked by

- 0020-app-smooth-playback — Play a cut smoothly (needs the composition the viewer plays)
- 0021-app-full-width-export — Export at full width (needs the frame-by-frame export)

## Out of scope for this slice

Exposure and white balance controls.
