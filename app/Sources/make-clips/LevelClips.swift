import Foundation
import TestClips

/// Two clips of six seconds that are far apart in loudness: noise with claps, one quiet.
func writeLevelClips(to folder: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, noise, claps) in [("loud.mov", 0.3, 0.6), ("quiet.mov", 0.03, 0.06)] {
        var track = TestRecordings.claps(at: [1, 2.5, 4, 5], seconds: 6, loudness: claps, noise: noise)
        // Little above 12 kHz, as from a camera: of full noise AAC drops highs, and the file
        // then measures under what was mixed.
        for index in track.indices.dropFirst(2) {
            track[index] = (track[index] + track[index - 1] + track[index - 2]) / 3
        }
        try await TestClips.write(to: folder.appendingPathComponent(name), frames: 150, width: 640, height: 360,
                                  fps: 25, moving: true, track: track)
    }
}
