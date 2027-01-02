# Design brief: the window

## Purpose

The owner turns a folder of recordings into a film. In this slice the window answers three
questions: which clips are in the folder, which of them cannot be opened and why, and what a
chosen clip looks like.

## Device

One window on a Mac (Apple M4, macOS 26), mouse and keyboard. Designed at 1280 x 800 points,
usable from 1000 x 640. Dark appearance only: the owner judges pictures against it.

## Layout

Wireframe option A, screens S1 and S3.

| Area | Place | Size | Holds |
|---|---|---|---|
| Toolbar | top | system | folder name, clip counts, Open Folder, show or hide chat |
| Clip list | left | 300 wide | one row per file: name, length, size, frame rate, or the reason |
| Viewer | middle | the rest | clip name, picture, scrub bar, play or pause, time |
| Chat | right | 280 wide | a heading and nothing else; can be hidden |
| Timeline | bottom, full width | 200 high | heading, zoom and snapping, ruler, clips; see below |

A control appears only when it does something. The play button and scrub bar appear with a clip.

## Timeline

Wireframe option A. The heading holds "Timeline", then, once the film has clips, Snap (a button
that stays down while snapping is on), zoom out, zoom in and Fit; on the right the number of
clips, the film's length and rate, and while a clip is trimmed its name and new length. Below it
a ruler (22 high) and the clips (48 high) in one row, without gaps; the playhead crosses both.
The whole film fits the width until it is zoomed, up to 12 points a frame; then ruler and clips
scroll sideways together, and the playhead is kept on screen.

| State | A clip |
|---|---|
| Normal | its name on the line colour |
| Selected | accent outline, and accent bars on its two ends |
| Pointer on an end (8 points) | the resize pointer |
| End dragged | follows the mouse, snapped; the others stay until it is let go |
| Dragged | follows the mouse, faded; a light line marks where it will go |
| File missing | the warning background |

A refused edit says why above the ruler. The Edit menu holds Undo and Redo with the step's name.
The Timeline menu holds Split at Playhead (S), Trim Start to Playhead (I), Trim End to Playhead
(O), Delete Clip (Delete), Move Clip Earlier and Later (Option Command arrows), Snapping (N),
Zoom In, Zoom Out and Zoom to Fit (Command +, -, 0). Keys without Command go to a text field
while one is typed into.

## Export sheet

Wireframe option A, screen S12, as far as the app can do it: a sheet over the window, 520
wide. It opens from the Export button, which is in the toolbar only when the film has clips.

| Row | Holds |
|---|---|
| Summary | the film's length and rate, the format, about how large the file gets |
| Size | 3840 x 2160 or 4096 x 2160; it is a property of the film |
| File name | a field; `.mp4` is added |
| Folder | the path and Choose Folder; `~/Movies` at first |
| Status | progress bar and percent, the result, or why Export is not possible |
| Buttons | Close and Export; Replace when the file exists; Cancel Export while running |

| State | Status | Buttons |
|---|---|---|
| Ready | empty, or that the file exists | Close, Export or Replace |
| Refused | the reason in the error colour | Export is off |
| Exporting | progress; the fields are off and the sheet cannot be closed | Cancel Export |
| Cancelled | no film was written | Close, Export |
| Done | name, size of the file, time taken | Close, Replace |
| Failed | the reason | Close, Export |

## Sound

| Place | Holds |
|---|---|
| Clip row, third line | the recording, offset and certainty; "uncertain: camera sound" with the button "Use This Recording"; "confirmed by you"; "No recording: camera sound"; a failed offset in the error colour |
| Clip list heading | "Matching sound 3 of 12" while matching runs |
| Recording of the film is gone | listed above the timeline with the missing clips; "Find Files..." takes a folder; no playing, no export |
| Under the viewer, with a clip chosen | the same words, with the reason of a failure; "Use This Recording" for an uncertain match; the Recording menu (the folder's recordings, Other File); the offset field and Set Offset; Use the Match once something was set by hand, named Undo Confirmation after a confirmation |

The certainty is the share of the clip's pieces that agree on the offset. A recording that is not
sure is named, not played: the words "uncertain: camera sound" stand in place of a percentage. A
typed offset is marked "typed", a recording picked by hand "chosen by hand", which has no
certainty.

## Picture

With the film in the viewer, one row under it, above the colour bar: "Picture" with the three
segments As It Is, Fit and Fill, and beside them in the secondary colour what that does to the
clip: "screen.mov: at its own size, black all round". It is about the selected clip of the
timeline, else the clip on screen. It is not there while the viewer shows a clip of the list,
which is always shown in its own size. A clip of a varying frame rate says so on a further line
of its row in the clip list.

A clip is shown the way its file says, upright, and the clip list names the upright size.

## Sound levels

With the film in the viewer, one row under the picture setting, closed at first: "Sound Levels"
with a chevron, beside it in the secondary colour what is set ("-14 LUFS, fades 1 s and 2 s,
crossfade 0.5 s"), and at the right "Measuring levels 40%" with a small spinner while the film's
sound is still being measured. A click opens three rows of number fields:

| Row | Holds |
|---|---|
| Loudness | the "Even loudness" checkbox, Target (LUFS), Peak (dBTP) |
| Scene and ends | Gain up to (dB), Fade in (s), Fade out (s) |
| Cuts | Crossfade (s) of the film; then the cut before the selected clip of the timeline, else the clip on screen: its crossfade (s), and "As the Film" once it has its own |

The first clip says "No cut before name"; a clip that goes on from the one before it, as the
second part of a split, says that it has no crossfade. A field takes its number on Return or
when it is left; Return leaves the field, so that the timeline's keys work again. A value
outside its range is refused with the range in the error colour under the rows, and the field
shows the old value. A film that cannot reach its target loudness says so, and why, in the
secondary colour under the row, also while the rows are closed. The export sheet says "Measuring the sound levels" with its percent before
the first frame is written; Cancel Export stops there too.

## Colour

| Place | Holds |
|---|---|
| Under the viewer | what the clip's file says, or what the user said; then the menus "This Clip", "Film Look: name" and "LUT: name or None" |
| Unknown clip | the question on the warning background with the buttons "Camera Log" and "Not Log" |
| Clip row | only when there is something to say: "Colour unknown: is it camera log?" in the accent colour, or "Camera log, set by you" and "Not log, set by you" |
| A LUT that cannot be used | the viewer shows its name and why, no picture; a file refused on choosing says so under the menus |
| Export sheet | the unknown clips that go out as recorded, on the warning background |

The bar is about the chosen clip of the list, else the chosen segment, else the clip under the
playhead.

## Colours, type, spacing

- Window `#1C1C1E`, panels `#232326`, viewer background `#141416`, lines `#3A3A3E`.
- Text `#E6E6E8`, secondary `#9A9AA0`, accent and selection `#3D84F7`, error `#FF6961`,
  warning background `#4A3A12`.
- System font. Headings 12 pt semibold, rows 13 pt, details 11 pt, times in monospaced digits.
- Spacing in steps of 4: 8 inside rows, 12 as panel padding.

## States

| State | Clip list | Viewer |
|---|---|---|
| Start | "Drop a folder of recordings here" and Open Folder | "No clip chosen" |
| Reading | rows appear one by one, "Reading 3 of 71" | usable for rows already read |
| Read | all rows | the chosen clip, or the film after a click or an edit on the timeline |
| Empty folder | "No .braw, .mov or .mp4 files in this folder" | "No clip chosen" |
| Folder error | the reason | "No clip chosen" |
| Unreadable clip | row with the reason in the error colour | the reason |
| Extension missing or off | warning above the rows that names the setting | |
| Clip loading | | "Opening the clip" |
| Clip cannot play | | the reason |
