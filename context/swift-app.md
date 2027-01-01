# The Swift app: what is settled

Recorded on 29 December 2026 from the user's answers. Where this file and `context/video-editor.md` disagree, this file is newer.

## Settled

- The editor becomes a native Mac app. The engine is rewritten in Swift.
- The code lives in this repository, in the folder `app/`. The Python tool stays as the reference for results.
- The window follows wireframe option A: viewer on top, timeline below, chat on the right. From option C: suggestions of the agent appear as dashed clips on the timeline and are accepted or rejected there.
- One document. Changes by hand and by the agent use the same edit operations. One accept per suggestion, and undo.
- A new film is 3840 x 2160. The size can be changed per film.
- A 4096x2160 clip fills the 3840x2160 frame with its sides cropped equally. 4096x1720 clips are shown whole, with bars.
- The frame rate of a film follows its clips. The user's clips since 16 October 2026 and all finished films checked run at 25; clips of early October run at 29.97.
- A clip with an uncertain sound match plays its camera sound until the user confirms the recording. Settled on 30 December 2026, ticket 0030.
- An ultrawide screen recording is shown whole with bars, at its own size, until the user chooses to fill the frame. Settled on 1 January 2027, ticket 0027.
- Tickets 0024 to 0027, 0029 and 0030 are merged into `swift-app` once every check passes and the main session has read the changes. When a check fails or cannot be run, the user is asked first. Settled on 1 January 2027. Nothing is merged into `main`.
- Voice input comes from system dictation or Superwhisper. The app has no speech code.
- The order: test `.braw`, edit by hand, edit in words, automatic first cut, words on the film, more pictures.

## Invariants

- I1: the app never writes, renames or deletes an original recording, and never writes into a folder that holds originals.
- I2: the viewer and the export use the same composition.
- I3: every change of the film goes through an edit operation of the engine.

## Facts from the test

Branch `spike/braw-swift`, `braw-test/README.md`. Clips from the user's camera open, decode at 55 to 63 frames per second and export through Blackmagic's media extension on an Apple M4.

## The earlier tickets

Tickets 0001 to 0018 were written for the Python tool and are not worked as written. 0001, 0003, 0016, 0017 and 0018 are dropped. 0002, 0004, 0005 and 0007 are requirements for the app. 0008, 0009, 0014 and 0015 are covered by 0025, 0027 and 0028. 0006 and 0010 to 0013 belong to later steps.

## Open decisions

- Whether OpenCode Go may be used from a video editor.
