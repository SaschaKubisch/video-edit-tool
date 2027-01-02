# The Mac app

A native Mac editor (Apple silicon, macOS 15 or later). Open a folder of recordings, choose a
clip to look at it, put clips on the timeline, trim, split, move and delete them, play the film
and export it to an MP4. The
settled decisions are in `context/swift-app.md`, the window in `DESIGN.md`.

```
swift test --package-path app                # the tests, from the repository root
app/scripts/build-app.sh                     # builds app/.build/VideoEdit.app, signed for this Mac only
app/scripts/smoke.sh                         # the window on generated clips, with screenshots
app/scripts/smoke.sh relink                  # save a film, move its clips, find them again
app/scripts/smoke.sh edit                    # edit the timeline by mouse and keys
app/scripts/smoke.sh mixed                   # a camera clip and a screen recording in one film
app/scripts/smoke.sh colour                  # looks per clip and the unknown-colour question
app/scripts/smoke.sh levels                  # sound values and a cut's crossfade, export, measure
app/scripts/smoke.sh switching               # 500 changes from clip to clip on generated clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh open       # open and play real clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh playback   # measure playback on real clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh export     # export a few seconds of real clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh match      # match the sound of real clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh colour     # compare colours with the Python tool
BRAW_CLIPS=FOLDER app/scripts/check-real.sh loudness   # export real clips and measure the file
BRAW_CLIPS=A MIXED_CLIPS=B app/scripts/check-real.sh mixed  # camera and phone clips on one film
```

`smoke.sh edit` sends mouse and keys, so it needs an unlocked screen and the front: it waits
for it and stops with that reason. Clicks and keys that are not the run's own are set aside
and noted in its log, except keys typed into a text field, which can fail it. `check-real.sh export` exports with no look against the camera frames, and
again with the looks against the frames graded on the processor (`VE_LOOK=none` leaves the
second out).

`.braw` clips need Blackmagic RAW 6.1 and its media extensions turned on in System Settings.
Some tests use Blackmagic's sample clips and are shown as skipped where those are not
installed.

Blackmagic's format reader runs in a process of its own. A `.braw` opened just as the last one
is closed is sometimes turned away by it (error -16504, "Peer connection was rejected by the
listener" in the system log), in 8 of 3164 opens measured in ticket 0029. The viewer and the
export then open the clip once more, for that error only, and say so in the log
(`subsystem == "local.video-edit"`). A file that was read before and still does not open is not
called damaged; the reason's second line holds the system's error codes.

## The timeline

"Add to Timeline" (or E) puts the whole chosen clip at the end of the film. The first clip sets
the film's frame rate; a clip of another size or rate joins it (see the next section). A new
film is 3840 x 2160. Click or drag on the ruler to move the playhead.

The film has no gaps: its clips follow each other. Editing is by hand:

| To | Do |
|---|---|
| select a clip | click it; a click under the clips deselects |
| trim | drag its left or right end, or put the playhead in it and press I (what is before goes) or O (what is from the playhead on goes) |
| move | drag it; a line shows where it will go. Option Command Left or Right moves it one place |
| split at the playhead | S (the clip under the playhead) |
| delete the selected clip | Delete; what follows closes up |
| undo, redo | Command Z, Shift Command Z; the Edit menu names the step |
| snapping on or off | N, or "Snap" above the timeline |
| zoom | Command + and Command -, Command 0 for the whole film; a zoomed timeline scrolls sideways |

The same commands are in the Timeline menu. While a text field is typed into, the keys without
Command belong to the field. A dragged end snaps to the playhead and to the ends of the other
clips when it comes within 8 points. A moved clip always lands between two clips. A drag builds
nothing until the mouse lets go, and is one step. After an edit the viewer stays on the picture
it showed; where that picture was cut away, on the nearest frame of its clip, and where the clip
is gone, where what followed begins. A film that was playing plays on.

## Clips of other sizes and frame rates

A screen recording and camera clips go into one film. The film keeps the frame rate it began
with, also when that clip is moved or deleted; only a film that was emptied takes another.

**Speed.** A clip of another rate keeps its speed. Each film frame shows the source picture that
is on screen at its time: 60 fps in a 25 fps film leaves pictures out, 25 in 60 repeats them.
Of a clip, as many whole film frames are taken as it fills; a rest shorter than one film frame
is left. Where a segment says `start` and `count`, these are frames at the film's rate, for
every clip. So all positions, cuts and snapping are whole numbers, and the parts of a split
show the same pictures as the clip did before.

**A phone's clips.** They are 30 a second in steps that are a little uneven (19, 20 and 21 six
hundredths of a second). Their rate is taken from the average over the file, not from the
shortest step, and each film frame is fitted to the picture of its time.

**Rotation.** A clip is shown the way its file says (the video track's transform; a phone writes
it instead of turning its pixels). Its width and height are those of the upright picture: a
clip filmed upright is 2160 x 3840, and with nothing chosen it stands in a 16:9 film with
black beside it. A mirrored or slanted transform, which no camera here writes, is applied as
it is. A film saved before this with a quarter-turned clip records the size as stored: the app
then lists the clip as having another picture size and does not take it.

**Size.** The rule is written once, in `Framing.swift`. With nothing chosen nothing is enlarged:
a larger picture is reduced until all of it is seen, a smaller one keeps its own size with black
around it (3440 x 1440 in 3840 x 2160 has black on all four sides). A 4096 x 2160 clip in a 16:9
film fills the frame with its sides cut, as before. Under the viewer, with the film in it,
"Picture" chooses for the selected clip of the timeline, else the one on screen: As It Is, Fit
(all of it, enlarged to the frame) or Fill (the frame covered, sides or top and bottom cut). It
is one step to undo, is saved, and both parts of a split keep it. Before this, a clip smaller
than the film was enlarged to fit; a film saved then opens with such clips at their own size.

**Sound and colour.** A screen recording plays its own sound unless a recording is paired with
it or chosen for it. It is not camera log, so it gets no look. At 29.97 a film frame begins
between two samples (every 1601.6 at 48 kHz); each piece's sound is placed at the nearest
sample, so at most half a sample from its place.

**Varying frame rate.** macOS screen recordings often have one. The app reads the time of each
picture from the file's index (not for `.braw`). Where the pictures do not follow one step, the
clip list says "Variable frame rate"; the film shows each picture from its own time on. The
rate shown for such a clip is the pace of its quick stretches, at most 60, and a film that
begins with it takes that rate.

### Edit operations

Every change of the film is a case of `FilmEdit` (`Film.swift`): `append`, `trim` (the stretch of
the clip a segment shows), `split` (before a film frame), `move` (before another segment or to
the end), `delete`, `framing`, `setSize`, `setRate` (only for a film without clips), the sound edits,
`levels` (the film's sound values), `crossfade` (of one cut), `relink` and `restore` (undo and
redo). A segment is named by an id that is saved with the film.
The first part of a split keeps it; an id is not given out again after a delete (an undone step
gives its id back). An edit that does not fit, such as a clip with no frame or one beyond its
material, is refused with a sentence and changes nothing. Times are whole frames.

### Undo

Each action of the user is one step on the document's undo manager: Add Clip, Trim, Split Clip,
Move Clip, Delete Clip, Set Picture, Change Size, Choose Recording, Set Offset, Confirm Recording, Use the
Match. Opening another film or going back to a saved version empties the steps.

What matching found and where moved files are is no step. Undo and redo change what the user
did and leave these as they are now: a match that came after a step is not lost with its undo,
and a match that was replaced since is not brought back (`FilmUndo.swift`).

`smoke.sh` and `check-real.sh` build their own copy of the app, `app/.build/smoke/VideoEdit.app`,
with the identity `local.video-edit.smoke`. Their runs add nothing to the recent films or the
autosaved films of the real app.

## The film's file

A film is a document, `NAME.videoedit`, with the File menu of a Mac app: New, Open, Open
Recent, Save, Duplicate, Save As, Rename, Move To and Revert To. It is saved by itself as you
work, and macOS keeps its versions. A film that was never saved is asked about when you close
it or quit; until then macOS keeps its copy in `~/Library/Autosave Information`. The window
holds one film: opening another takes its place.

- The file (JSON) holds what was chosen: the size, the frame rate, the segments with their
  picture setting and, for a clip of another or a varying rate, that rate; with their
  ids (a film saved before they had ids opens with them numbered in order) and, of each
  clip, its path, length, picture size, file size and whether it has sound. Of the sound it
  holds, per clip, the recording's path and size in bytes, what matching found (the offset, or
  why the measurement failed, and the certainty) and what was set by hand. The sound levels
  (`soundLevels`) and a cut's own crossfade (`crossfade`, on the segment after the cut) are in
  it only when they differ from the starting ones. It holds a format
  version. A file of a newer version, or with a field this version does not know, is refused
  and left as it is. A ticket that adds something to the film adds it to the file
  (`FilmFile.swift`); `everyStoredPropertyOfAFilmIsOneTheFileKnows` fails until it does.
- The film is never saved into a folder that holds originals, or below one: the rule is the
  export's (below). This holds for autosave too, and for a folder that receives a recording
  after the film was saved there.
- Clips that are gone are listed above the timeline. The film can still be changed and saved,
  but not played or exported. "Find Clips" takes a folder; a file in it is accepted when its
  name, length, picture size and file size fit. Subfolders are not searched.
- A recording the film plays from is listed the same way when it is gone or when another file
  is in its place. A file of the chosen folder is taken when its name and size in bytes fit.
  Until then the film is not played or exported: the camera sound never takes its place
  unasked.
- A film that is opened again plays and exports the sound it was saved with, without matching.
  Opening a folder afterwards matches its clips again.

## Sound

After a folder is read, each clip is paired with a recording of the same folder (`.wav`,
`.flac`, `.aif`, `.aiff`) and the offset between the two is measured. The offset is audio time
minus video time.

- A recording with the clip's own name stays with that clip. A recording named after a clip,
  also one that is not in the folder, is never guessed for another by length and order.
- Otherwise the first choice follows the Python tool (`matcher.py`): the lengths and the order of
  the file names decide, and where several lengths are close the sound decides.
- The camera sound is then cut into pieces of 4 seconds (the first 60 seconds of the clip, so at
  most 15), and each piece is looked for in the recording on its own, near a place where the
  sound as a whole fits. Pieces within 50 ms of one offset agree.
- The recording that the clip's name, or length and order, point to is sure when at least 2
  pieces agree and they are at least half of the pieces the recording reaches. A clip that gives
  fewer than 2 pieces (shorter than about 8 seconds, or a recording that barely meets it) is sure
  when the offset of its whole sound stands out: the best place is at least twice as strong as
  the next.
- A clip that is not sure of its first choice is compared with every recording no other clip is
  sure of, whatever its length. One picked out of many must agree more: at least 4 pieces and
  three quarters of them. So a clip shorter than about 16 seconds is never paired by searching.
  The one whose pieces agree best is taken; each recording goes to one clip. Where none agrees,
  the first choice stays, as uncertain. Up to 15 minutes of a recording are searched, at its
  three best places.
- **An uncertain recording is not played.** The clip keeps its camera sound until the user takes
  the recording with "Use This Recording". That is a setting by hand: it stays when the folder is
  matched again and is saved with the film. A typed offset or a recording chosen by hand counts
  the same. "Undo Confirmation" goes back.

The offset itself is found from the sound, high-passed at 500 Hz, with every frequency given the
same weight, so that one loud moment does not outweigh the rest. Where the pieces agree on a place
more than 50 ms from that of the first 60 seconds, as in a recording that was running long before
the clip, their offset is used. The Python tool instead looks where the rhythm of the two fits
best, so the two can differ.

- Under each clip of the list: the recording, the offset and the certainty, or "No recording".
  An uncertain one says "uncertain: camera sound" and has the button, a confirmed one says
  "confirmed by you". An offset that cannot be measured is shown as failed. Such a clip, and a
  clip without a recording, keeps its camera sound.
- The certainty is the share of the pieces that agree (100% for a short clip whose offset stands
  out). It is no proof, and a recording chosen by hand shows none.
- The viewer and the export play the recording in place of the camera sound. Where the
  recording starts later or ends earlier than the clip there is silence.
- Under the viewer: choose another recording, or type an offset (-30 to 30 seconds). Both
  stay when the folder is matched again. "Use the Match" drops them.
- Matching reads the first 60 seconds of each clip: a recording that starts later than that in
  a longer clip is not found. Clock drift over long clips is not corrected.
- The matches and what was set by hand are saved in the film's file, also when the film has no
  clips yet. A film that was not saved keeps them only as long as the app keeps the film.

`check-real.sh match` opens every file of the folder, prints each clip's recording and offset and
what the pieces found in every pair that was measured,
and exports 4 seconds of one matched clip to a temporary folder to check that the recording is
at the measured place. It fails for a folder without recordings.

## Colour

A clip recorded as camera log looks flat until a LUT (a colour table, `.cube`) turns it into
normal video. The app gives that look to log clips only.

**What a clip is.** Read from the file, never guessed from the picture or its extension:

| The file says | The clip is | Look |
|---|---|---|
| `.braw`: `viewing_gamma` "Blackmagic Design Film", colour science generation 5, no 3D LUT of its own applied | camera log | yes |
| `.braw`: gamma "Blackmagic Design Video", "Blackmagic Design Extended Video" or "Rec.709", or the clip's 3D LUT is applied | converted | no |
| other video tagged Rec.709, sRGB or SMPTE 240M, such as a screen recording | converted | no |
| anything else: another gamma ("Blackmagic Design Custom" too), another generation, no tag, or a Blackmagic camera file that names no gamma | unknown | no, and the user is asked |

`.braw` pictures are tagged Rec.709 whatever they hold, so their gamma comes from the movie's
own metadata (`moov/meta`), which AVFoundation does not hand out. A `.sidecar` file beside the
clip overrides it, as it does in the decoder. Video from another camera that records log and
tags it Rec.709 is taken for converted: say so per clip.

**The user's word.** "This Clip" under the viewer: as the file says, camera log, or not log.
It belongs to the clip's file and counts for every segment of it.

**The looks of the film.** One base look for all log clips: Blackmagic's "Gen 5 Film to Video"
(default) or the ARRI look. On top of it at most one creative LUT, a `.cube` file of the
user's, also on log clips only. A LUT that is missing or not supported stops the picture and
the export with its name; the film is never shown without a look it should have.

Each change is one step to undo (Set Clip Colour, Change Look, Add LUT, Remove LUT) and is
saved in the film. A film saved before opens unchanged.

**Where the LUTs come from.** Neither maker's file is in the app or in git. They are read from
DaVinci Resolve's folder, `/Library/Application Support/Blackmagic Design/DaVinci
Resolve/LUT` (`VE_LUT_ROOT` names another). The ARRI look is a 65-point cube built in memory:
Gen 5 Film to linear light (Blackmagic's published curve and primaries), to ALEXA Wide Gamut
and LogC EI 800 (ARRI's published curve and matrix), then Resolve's `Arri Alexa LogC to
Rec709.dat`. Sources are named in `ArriLook.swift`.

One cube against the two steps done one after the other, in levels of 255
(`LookTests`, 35937 colours each):

| Cube | Colours of real surfaces: mean, most, share over 2 | The whole input cube |
|---|---|---|
| 33 points | 0.63, 12.4, 4.8% | 1.59, 89, 13% |
| 65 points (used) | 0.19, 7.0, 0.48% | 0.55, 82, 5.1% |

The large differences are in input colours no surface gives: they come out of the gamut matrix
as negative light, which the curve and ARRI's LUT clip, and no cube follows that kink.

**Picture tracks.** The composition has one picture track for Blackmagic RAW clips and one for
all others (`Composition.swift`). On one track for both, an H.264 piece that began between two
key frames, after a camera clip, stood still in the viewer, and the export wrote the camera's
last picture in its place, without an error (ticket 0031). H.264, HEVC and ProRes share a track
and play and export right from between key frames (`CodecChangeTests`).

**Viewer and export** draw a film with a look through one compositor (`LookCompositor.swift`):
the decoded code values go into the LUT as they are, and the result is tagged Rec.709. A film
without a log clip is built as before.

## Sound levels and fades

Every film has these values, changed under the viewer in "Sound Levels". Each change is an edit
that can be undone, and is saved with the film. A film saved before there were values gets the
starting ones, so it sounds different from before.

| Value | Starting | Range |
|---|---|---|
| Even loudness | on | |
| Target loudness, each scene and then the film | -14 LUFS | -40 to -5 |
| True peak at most | -1 dBTP | -12 to 0 |
| Gain at most | 12 dB | 0 to 30 |
| Fade in, fade out | 1 s, 2 s | 0 to 30 |
| Crossfade at each cut | 0.5 s | 0 to 5; a cut may have its own |

- **Scene.** What plays as one: a segment of the timeline, together with the segments after it
  that go on in the same file where it ends, as the parts of a split take do. A scene has one
  gain, and no crossfade inside it. The parts of a split that are moved apart are two scenes.
- **Crossfade.** Equal power, centred on the cut. It never changes the length of the film or
  the place of a picture. Each side reaches only as far as the other clip has sound beyond the
  cut, and at most half of either scene. Where neither has any, the sound fades out before the
  cut and in after it, without overlap. A crossfade of 0 still ramps 5 ms on each side, so that
  a cut does not click. A clip without sound is silence.
- **Film fades.** In from the first sample, out to silence at the last.
- **Loudness.** ITU-R BS.1770 (gated, integrated) and the true peak, oversampled four times,
  both measured in the app. As the Python tool does it: each scene's own gain brings it to the
  target, at most the gain limit; then one gain for the whole film, without that cap, brings
  the film to the target; a limiter takes the peaks. A scene with no loudness (silent, or
  under 0.4 s) has no gain of its own. A film with no sound above -70 LUFS is left as it is.
- **Limiter.** A gain over film time, one point every 5 ms with straight lines between them,
  held 0.5 dB under the peak limit: down within the 5 ms before a peak, up again with a time
  of 50 ms. It is worked out from measured blocks, not while the sound runs, so a sample's
  gain depends on its place in the film alone: the viewer, also after a jump, and the export
  multiply by the same numbers. The film's gain is corrected until the limited film is at the
  target. The window says so when the target cannot be reached.
- The loudness is worked out before the encoder: AAC drops some highs, and a file of
  full-band noise reads about half a LU under it.
- **Measuring** runs in the background, per source file in slices of 100 ms, and what was
  measured is kept while the app runs (about 10 MB for an hour of sound): a later edit reads
  only what is new. The window says
  while it measures; the viewer plays meanwhile with what is known, and an export waits.
- The viewer and the export take their gains from one plan (`SoundPlan.swift`): the export
  mixes with it, the player runs it in a tap on the composition's sound tracks.

## Export

- H.264 at about 45 Mbit/s and stereo AAC at 256 kbit/s in an MP4, at the film's size
  (3840 x 2160, or 4096 x 2160) and frame rate.
- Each clip goes into the frame as its picture setting says (above), as in the viewer.
- Clips with other numbers of channels, as a mono screen recording beside a stereo clip, each
  keep their own: the composition has one sound track for each number, and a second one of it
  where two scenes of that number sound at once.
- Camera sound of any channel count becomes stereo: the odd channels (1, 3, ...) go left,
  the even ones right, added up. One channel goes to both sides. The levels above are applied
  to that, and the sum is held within full scale.
- The film is written under a temporary name and renamed when it is complete. A cancelled or
  failed export leaves no file, and an older file of the same name stays as it was.
- Nothing is written into a folder that holds originals, or below one: the folder of a clip
  of the film or of a recording it names, the folder that is open, or a folder with a `.braw`,
  `.wav`, `.flac`, `.aif` or `.aiff` file.

An export in which nothing moves for 60 seconds (`exportStallLimit`) is ended: its readers
and writer are cancelled, the partial file is removed, and the sheet says so and offers to
start again. Anything that moves counts: a picture or sound buffer read or written, also while
the sound is measured and while left-out frames are read again. A slow export that moves is
never ended. Time during which the Mac sleeps does not count. The readers are cancelled from another thread, which Apple's header asks not to do
while one reads; a test shows that a standing read does come back. Should it not, the export
still ends for the window, and the thread that stands is left behind until the app quits.

The sheet asks whether the chosen folder may be written to once for each change of the name, folder,
size, film or open folder and after each export, not on each redraw: the rule lists every folder above
the target. Export asks again at the moment of writing, and so does the engine.

The Export button is in the toolbar once the timeline has a clip. The size chosen in the sheet
is the film's size, so the viewer shows the film in it too.

## Playback

The viewer plays the composition of the film, rendered no larger than the picture area. While the film plays, the picture keeps its size, and it takes the new one when playing stops: a
player that gets another size while it plays stood for about 0.8 s (ticket 0031). The area changes
when a bar under the viewer does, not only with the window.

While the film is meant to play and no new picture comes, the viewer goes on by itself from
the place where it stands (`StallWatch` decides, `PlaybackKeeper` does it): after half a second
when the player was paused, 3 s when it says it plays, 5 s when it says it waits. After three
tries without getting on it stops, and the window says so. A pause by the user stays a pause,
the keys that AVKit's own view takes (space, J, K, L, arrows) included. A picture that stands, as in
a screen recording while nothing moves, is not a stop: the composition gives a new picture for every
frame of the film all the same. The end of the film, a
seek and a film that is being opened start no recovery. The player view takes no system media
keys: the app could not tell their pause from a fault. Each rate change (with the system's
reason), wait and stall is logged (category `player`), as is each recovery. The cause of the
stops seen on 2 January 2027 is not known (ticket 0032).

`check-real.sh playback` plays films of cuts, two clips on top of each other (a composition
built only for the measurement, both clips decoded for every frame) and jumps while playing. It
counts the frames the player hands out, and compares that with the changes of the picture on
the screen. A frame is dropped when it never arrives, late when it arrives more than half a
frame's duration after it was due. Start-up (from pressing play to the first moving frame) is
counted apart. The report is written to `app/.build/playback-report.md`. The command fails when
a picture is dropped after the first second of a stretch and more than half a second after a
cut, or when one stays on the screen for more than half a second while the film plays (also
when that is because the pictures after it never came). It counts and prints every recovery, so
that a recovery cannot hide a loss. A busy Mac can drop pictures and fail
it; run it again at a lower load before reading anything into that. `check-real.sh mixed`
judges its playback the same way.

### Measured on 29 December 2026

Mac with Apple M4 and 16 GB, 60 Hz screen, clips on a USB SSD, window 1280 x 800 (picture area
674 x 424 pixels), sound muted. The Mac was busy with other work the whole time: load average
between 6 and 18, unless said otherwise. About 30 s of cuts, 5 to 10 s of overlap and 8 jumps per
film.

| Clips | Film | Dropped | Late | Start-up | Picture after a jump (median) |
|---|---|---|---|---|---|
| 4096 x 2160 | 25 fps, two runs | 0 | 0 | 0.6 to 0.7 s | 0.8 to 0.9 s |
| 4096 x 1720 | 29.97 fps, three runs | 0 in cuts and overlap; 9 of 240 after jumps in one run | 0 | 0.5 to 1.2 s | 0.8 s |
| 4096 x 2160 | 29.97 fps, three runs | 0 | 0 | 0.5 to 0.8 s | 0.8 s |
| both sizes in turn | 29.97 fps, three runs | 7 of 890 in cuts in one run, a 0.27 s hold on screen | 0 | 0.5 to 0.7 s | 0.7 to 0.8 s |

Large window (3440 x 1290 points, picture area 2834 x 914 pixels), 29.97 fps, both frame sizes,
two runs:

| Run | Load average | Dropped frames | Longest hold on screen |
|---|---|---|---|
| first, stretches before the load rose | 13 to 18 | 0 | 0.06 s |
| first, stretches after | 24 to 39 | 97 and 130 in cuts, 29 and 14 in overlaps | 4.4 s |
| second | 12 to 17 | 4 of 240 after jumps, 0 in cuts and overlap | 0.05 s |

One more drop was seen in a comparison run at the decoded size (no scaling to the picture area),
which the app does not do: 77 of 893 frames of 4096 x 1720 cuts, with the picture standing for
2 s, at load 15.

### Why frames were dropped

Not shown. The many drops in the large window came while other work drove the load far up, and
did not come back at lower load, so load is the likely reason for those. That does not cover the
few drops at load 10 to 15. Reading a file for the first time does not explain them: a run over
clips that no run had played before dropped none.

### Preview copies

None are built. Whether they are needed is not settled: without heavy load on the Mac, films of
cuts and of two overlapping clips mostly played without a dropped frame, and no frame was ever
late, but a few stretches lost frames. A measurement on an idle Mac would show whether those
remain.

At 25 and 29.97 fps on a 60 Hz screen, frames stay on screen for two or three refreshes in turn.
That slight unevenness comes from the screen, and is not counted as a fault here.
