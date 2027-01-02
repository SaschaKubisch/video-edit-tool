import Foundation
import TestClips

// make-clips FOLDER: writes the generated clips of the smoke run into FOLDER/clips and
// makes the empty folder FOLDER/empty. `make-clips FOLDER playback` also writes clips of two
// frame sizes into FOLDER/playback, to try the playback measurement without real footage.
let playback = CommandLine.arguments.count == 3 && CommandLine.arguments[2] == "playback"
// `make-clips FOLDER mixed` writes only the clips of `smoke.sh mixed`, into FOLDER/mixed.
if CommandLine.arguments.count == 3, CommandLine.arguments[2] == "mixed" {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("mixed")
    try await writeMixedClips(to: folder)
    exit(0)
}
// `make-clips FOLDER levels` writes only the clips of `smoke.sh levels`, into FOLDER/levels.
if CommandLine.arguments.count == 3, CommandLine.arguments[2] == "levels" {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("levels")
    try await writeLevelClips(to: folder)
    exit(0)
}
// `make-clips FOLDER screen` writes 15 s of a screen recording, for check-real.sh mixed.
if CommandLine.arguments.count == 3, CommandLine.arguments[2] == "screen" {
    let file = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("screen.mov")
    try await TestClips.writeScreen(to: file, frames: 900, loudness: 0.12)
    exit(0)
}
guard CommandLine.arguments.count == 2 || playback else {
    print("usage: make-clips FOLDER [playback|mixed|screen|levels]")
    exit(2)
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let clips = root.appendingPathComponent("clips")
for folder in [clips, root.appendingPathComponent("empty")] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
}
try await TestClips.write(to: clips.appendingPathComponent("a.mov"), frames: 120, width: 640, height: 360, fps: 24)
try await TestClips.write(to: clips.appendingPathComponent("b.mov"), frames: 90, width: 1024, height: 430, fps: 30)
try await TestClips.write(to: clips.appendingPathComponent("c.mp4"), frames: 48, width: 640, height: 360, fps: 24)
for name in ["damaged.braw", "damaged.mov"] {
    try Data("not a video".utf8).write(to: clips.appendingPathComponent(name))
}
try await writeSoundClips(to: root.appendingPathComponent("sound"))
// For smoke.sh colour: a camera log clip, normal video and a clip that names no gamma.
let colour = root.appendingPathComponent("colour")
try FileManager.default.createDirectory(at: colour, withIntermediateDirectories: true)
try await TestClips.write(to: colour.appendingPathComponent("log.mov"), frames: 120, width: 640, height: 360, fps: 24,
                          metadata: ["viewing_gamma": "Blackmagic Design Film", "viewing_bmdgen": "5"])
try await TestClips.write(to: colour.appendingPathComponent("video.mov"), frames: 48, width: 640, height: 360, fps: 24)
try await TestClips.write(to: colour.appendingPathComponent("unknown.mov"), frames: 48, width: 640, height: 360, fps: 24,
                          tagged: false)
if playback {
    let folder = root.appendingPathComponent("playback")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, height) in [("w1", 430), ("f1", 540), ("w2", 430), ("f2", 540)] {
        try await TestClips.write(to: folder.appendingPathComponent("\(name).mp4"), frames: 150, width: 1024, height: height, fps: 25, moving: true)
    }
}
