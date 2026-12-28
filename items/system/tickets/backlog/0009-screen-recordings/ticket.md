# 0009 — A film from one OBS recording

Summary: An OBS recording (.mov or .mp4, sound inside, no clap, no recorder) goes through the whole tool: import, scenes, page, subtitles, final render.
Parent: context/video-editor.md
Kind: feat

## Type

AFK

## What to build

Today `convert` skips every file that is not `.braw`, matching needs a separate sound file, and all sources of a film need the same frame rate. The recording checked on 23 December 2026 was H.264, 3440x1440, 60 frames per second, Rec.709.

After this ticket the user starts a project from a folder of recordings and gets the same page as for camera clips. The picture is brought to the film's frame rate. The frame is 1920x1080 or the size the user names; an ultrawide recording is cropped or fitted by an explicit setting. Today a picture smaller than the frame is never enlarged: a 1280x720 clip is a small box in a black 4096x2160 frame. The film frame follows the recordings, and enlarging is a setting. The search for camera movement is off for screen recordings, because scrolling would count as movement; scenes come from pauses in speech.

## Blocked by

- 0008-look-per-source — Each clip has its own base look (needs the base look per clip: a recording has none)

## Steps

1. Confirm the baseline: run the full test suite and record its result before changing anything — proves: the checks pass from the start
2. Add a decoder for .mov and .mp4 beside the one for .braw, with exact frame positions also for a variable frame rate — proves: cuts land on the right frame
3. Accept a source whose sound is in the video file, with offset 0 and no clap — proves: no recorder is needed
4. Cut scenes at pauses in speech for this kind of source — proves: scrolling cuts nothing
5. Bring sources to the film's frame rate and place them in the frame — proves: 30 and 60 fps can be in one film
6. End to end with a generated recording: import, remove a scene, add a subtitle, render, then compare length, sound position and colours with known values — proves: the whole way works
7. Run the full test suite and bring README.md, SPECS.md and CHANGELOG.md in line with the change — proves: nothing else broke

## Completion conditions

Every command exits 0.

```
.venv/bin/python -m unittest tests.test_decoder_ffmpeg
.venv/bin/python -m unittest tests.test_screen_recording
.venv/bin/python -m unittest tests.test_screen_recording_e2e
.venv/bin/python -m unittest discover -s tests
```

NOT CHECKED
- A real OBS recording: ticket 0014.

## Open decisions

- The frame of the engineering videos: 1920x1080 or 2560x1440.
