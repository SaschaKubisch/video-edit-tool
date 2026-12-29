# braw-test

A test, not the product. It answers one question: can a third-party macOS app open Blackmagic `.braw` clips through AVFoundation, using the Apple media extension that ships with Blackmagic RAW 6.1, well enough to play and export a cut?

**State on 2026-12-29: yes.** With Blackmagic RAW 6.1 installed and its media extensions enabled, real BMPCC 4K clips open, decode, play and export. See "Results with real clips". Open: the export size, camera sound with 16 channels, and a comparison with DaVinci Resolve.

## What is here

- `Sources/BrawKit`: the shared code (LUT parsing, the cut as an `AVMutableComposition`, export, probe, bench, generated test clips).
- `Sources/braw-test`: the command line tool.
- `Sources/BrawApp`: a one-window app. Drop or choose two clips, an optional WAV and a LUT; play, pause, scrub, export. It plays the same composition that it exports. The app always cuts the first 48 frames of each clip; other ranges are only on the command line.
- `Tests/BrawKitTests`: `.cube` parsing, frame ranges, WAV offset sign, and exports of generated clips with known colours.

## Build

macOS 15 or later (built on macOS 26.6.2, Xcode 27.3, Swift 6.4).

```
cd braw-test
swift build -c release
swift test
./scripts/build-app.sh      # build/BrawTest.app, ad hoc signed ("sign to run locally")
open build/BrawTest.app
```

## Signing and entitlements

The app calls `MTRegisterProfessionalVideoWorkflowFormatReaders()` and `VTRegisterProfessionalVideoWorkflowVideoDecoders()` at start. Apple's pages say that embedded media extensions become available to any app that opts in, after the user has installed **and run** the app that contains them. The pages read here name no entitlement or special signing for the app that uses them. This build is ad hoc signed, not sandboxed and without hardened runtime. Whether that is enough in practice is not measured, and a sandboxed or notarised build is not tested.

- https://developer.apple.com/documentation/mediaextension
- https://developer.apple.com/documentation/mediatoolbox/mtregisterprofessionalvideoworkflowformatreaders()
- https://developer.apple.com/documentation/videotoolbox/vtregisterprofessionalvideoworkflowvideodecoders()

## After installing Blackmagic RAW 6.1

1. Install Blackmagic RAW 6.1 from Blackmagic's support page (you accept the licence yourself).
2. Start the installed Blackmagic RAW Player once, so that macOS registers the extensions.
3. System Settings, General, Login Items & Extensions, Media Extensions: enable the Blackmagic entries.
4. Run:

```
cd braw-test
swift build -c release
B=.build/release/braw-test
P="/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw"
L="/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT/Blackmagic Design/Blackmagic Gen 5 Film to Video.cube"
mkdir -p /tmp/braw-out

$B probe "$P"
$B bench "$P"
$B play "$P" "$P" --lut "$L"
$B export "$P" "$P" --lut "$L" /tmp/braw-out/cut.mp4
./scripts/build-app.sh && open build/BrawTest.app
```

If the installer replaced the Speed Test app, use any other `.braw` file for `P`. `profile.braw` is a small benchmark file without real camera material and may have no sound, so repeat the commands with two real camera clips (`A.braw`, `B.braw`) and the Zoom recording:

```
$B probe A.braw
$B bench A.braw
$B export A.braw B.braw --lut "$L" --a 0:120 --b 240:360 /tmp/braw-out/cut.mp4
$B export A.braw B.braw --lut "$L" --wav ZOOM.wav --offset 12.5 /tmp/braw-out/cut-wav.mp4
```

Then look at the exported picture and compare it with the same frame in DaVinci Resolve (see the next section).

## How it cuts, and what that means

- `--a START:END` is in frames of that clip, END excluded. Default: the first 48 frames. A and B must have the same frame rate. If B has another size, it is scaled to fit A's frame.
- `--offset` is `t_audio - t_video` in seconds, where `t_video` is time on the exported cut. Positive: the event is later in the WAV, so the start of the WAV is skipped. With `--wav`, the camera sound is left out. One offset applies to the whole cut.
- Colour: the Core Image context has no working colour space, so nothing is converted. The `.cube` receives the decoded R'G'B' code values as they are, and the output is tagged Rec.709. `Blackmagic Gen 5 Film to Video` expects Blackmagic Film Gen 5 log input. For the one BMPCC 4K clip compared, the extension delivers log and the LUT is right. For Blackmagic's `sample.braw` it delivers an already converted picture, and the LUT makes it far too contrasty. So the app must check each clip's gamma before it applies the LUT.
- LUT: `CIColorCube` accepts a cube size of 2 to 128 (read from the filter's attributes); the Blackmagic LUT is 33. Only the input range 0 to 1 is accepted.
- Export: `AVAssetExportPresetHighestQuality`, H.264 and AAC in MP4.
- Output check after each export: frame count, size, duration (within 0.05 s), audio present, codec `avc1`.
- `probe` looks for installed media extensions in `/Applications` and with `pluginkit`. Neither was seen listing a media extension on this Mac, because none is installed; the check is therefore untested on a positive case. Whether an extension is **enabled** shows only when a file opens (`format reader extension:` line) or when the decoder reports it is disabled.

## Results

Measured 2026-12-29, Apple silicon, release build. The generated clips are flat-colour ProRes 422; their speed says nothing about `.braw` speed.

| What | Generated `.mov` 320x180 | Generated `.mov` 1920x1080 | `profile.braw`, no extension | `.braw` with Blackmagic RAW 6.1 |
|---|---|---|---|---|
| probe: opens | yes, decodable and playable | not run | no: AVFoundationErrorDomain -11828, OSStatus -12847 | not run |
| time to first frame | 192 ms | 410 ms | fails to open | not run |
| sequential decode (BGRA, 48 frames) | 948 fps | 352 fps | fails to open | not run |
| 20 random seeks, median / max | 33 / 133 ms | 36 / 42 ms | fails to open | not run |
| export with the 33-point LUT, 96 frames | 0.47 s, check OK | 1.54 s, check OK | fails to open | not run |
| AVPlayer playback of a 4 s cut, no window | 95 of 96 frames in 4.35 s | 95 of 96 frames in 4.67 s | not run | not run |
| app: load and play (smoke run) | status 96 frames; player at 0.75 s after 1.5 s of play | not run | not run | not run |

### Results with real clips

Measured 2026-12-29 on an Apple M4 with 16 GB, clips read from the external drive, one run each, load average about 8 to 11. The column "with Blackmagic RAW 6.1" above is answered here.

| What | 4096x1720, 155 frames, 29.97 fps | 4096x2160, 415 frames |
|---|---|---|
| time to first frame | 818 ms | 799 ms |
| sequential decode (BGRA) | 55.0 fps | 63.3 fps |
| 20 random seeks, median / max | 66 / 79 ms | 58 / 72 ms |

- Playback of a 5.005 s cut of two 4096x1720 clips with the LUT, no window: 149 of 150 frames delivered in 6.123 s. The time includes the start; whether playback stutters is not known.
- Export of the same cut with the LUT and camera sound: 3.7 s, 150 frames, sound present. The check fails on size only: `AVAssetExportPresetHighestQuality` scales 4096x1720 to 3840x1612.
- Export with a separate WAV: 4.1 s, 150 frames. That the sound is in step was not checked by ear.
- Colour, frame 30 of one clip, compared with the Python tool's decode at 1024 pixels wide: PSNR 38.2 dB without the LUT and 36.2 dB with it. The Swift side is an H.264 export, so part of the difference is compression. Not compared with DaVinci Resolve.
- Blackmagic's `profile.braw` (4 frames, 16 sound channels): export with camera sound fails with -11855, export with a separate WAV works. The first `probe` after enabling the extensions failed once with -16504 and later ones worked; the cause is unknown.
- Blackmagic's `sample.braw` (1 frame): a cut of two copies exported 1 frame instead of 2. The cause is unknown; the 150-frame exports are complete.

Not tested by hand: the app's drag and drop, file dialogs, scrub slider and Export button.

The smoke run of the app:

```
SMOKE_A=/tmp/braw-out/a.mov SMOKE_B=/tmp/braw-out/b.mov build/BrawTest.app/Contents/MacOS/BrawApp
```

Generated clips: `.build/release/braw-test make-test-clips /tmp/braw-out` writes `a.mov`, `b.mov` and `event.wav`.
