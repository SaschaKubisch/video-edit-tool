# The Mac app

The video editor as a native Mac app (Apple silicon, macOS 15 or later). What is settled is
in `context/swift-app.md`, how the window looks in `DESIGN.md`.

It opens a folder of recordings, lists the clips and plays one, and writes the film to an
MP4. The timeline, on which clips are put by hand, is not built yet: the Export button
appears only when the film has clips, so in this state of the app it does not appear.

```
swift test --package-path app          # from the repository root
app/scripts/build-app.sh               # app/.build/VideoEdit.app, signed for this Mac only
app/scripts/smoke.sh                   # the window's states with generated clips, with screenshots
BRAW_CLIPS=FOLDER app/scripts/check-real.sh open     # read and play real clips
BRAW_CLIPS=FOLDER app/scripts/check-real.sh export   # export a few seconds of real clips
```

`.braw` clips need Blackmagic RAW 6.1 and its media extensions turned on in System Settings.
Some tests use Blackmagic's sample clips and are shown as skipped where those are not
installed.

## Export

- H.264 at about 45 Mbit/s and stereo AAC at 256 kbit/s in an MP4, at the film's size
  (3840 x 2160, or 4096 x 2160) and frame rate.
- A 4096 x 2160 clip fills a 3840 x 2160 film: the full height is kept and the sides are cut
  equally. Every other clip of another shape is shown whole, with black bars.
- Camera sound of any channel count becomes stereo: the odd channels (1, 3, ...) go left,
  the even ones right, added up and held within full scale. One channel goes to both sides.
- The film is written under a temporary name and renamed when it is complete. A cancelled or
  failed export leaves no file, and an older file of the same name stays as it was.
- Nothing is written into a folder that holds originals, or below one: the folder of a clip
  of the film, the folder that is open, or a folder with a `.braw` or `.wav` file.
