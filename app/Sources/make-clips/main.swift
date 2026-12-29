import Foundation
import TestClips

// make-clips FOLDER: writes the generated clips of the smoke run into FOLDER/clips and
// makes the empty folder FOLDER/empty.
guard CommandLine.arguments.count == 2 else {
    print("usage: make-clips FOLDER")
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
