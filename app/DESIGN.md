# Design brief: the window

## Purpose

The owner turns a folder of recordings into a film. In this slice the window answers three
questions: which clips are in the folder, which of them cannot be opened and why, and what a
chosen clip looks like. Editing, sound matching, colour and export come later and have no
controls here.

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
| Timeline | bottom, full width | 200 high | a heading and the words "The film has no clips yet." |

A control appears only when it does something. The play button and scrub bar appear with a clip.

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
| Read | all rows | the chosen clip |
| Empty folder | "No .braw, .mov or .mp4 files in this folder" | "No clip chosen" |
| Folder error | the reason | "No clip chosen" |
| Unreadable clip | row with the reason in the error colour | the reason |
| Extension missing or off | warning above the rows that names the setting | |
| Clip loading | | "Opening the clip" |
| Clip cannot play | | the reason |
