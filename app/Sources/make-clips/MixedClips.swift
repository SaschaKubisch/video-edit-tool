import CoreMedia
import Foundation
import TestClips

/// A camera clip and a screen recording as the user has them (4096 x 2160 at 25 fps,
/// 3440 x 1440 at 60 fps), and a small recording of a varying frame rate.
func writeMixedClips(to folder: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await TestClips.writeCamera(to: folder.appendingPathComponent("camera.mov"), frames: 50)
    try await TestClips.writeScreen(to: folder.appendingPathComponent("screen.mov"), frames: 180, loudness: 0.12)
    // 60 pictures a second, then none for a second, then 60 again.
    let times = (Array(0..<30) + Array(90..<120)).map { CMTime(value: CMTimeValue($0), timescale: 60) }
    try await TestClips.write(to: folder.appendingPathComponent("varying.mov"), frames: times.count, width: 640,
                              height: 360, fps: 60, times: times, end: CMTime(value: 120, timescale: 60))
}
