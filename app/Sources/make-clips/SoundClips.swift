import Foundation
import TestClips

/// Clips whose camera sound has claps, and recordings that hear them at another time:
/// C001 with a recording of its own name, 0.5 s later; C002 with a Zoom name, 0.4 s
/// earlier; C003 with a silent recording; C004 with none; C005 with a recording of its own
/// name that holds another sound.
func writeSoundClips(to folder: URL) async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let claps = [[1.5, 2.7, 4.1, 5.4], [1.9, 2.4, 3.3, 5.0, 6.6, 9.1, 10.3], [1.2, 3.9, 4.6, 6.1], [2.2, 3.1, 5.8],
                 [1.1, 2.9, 5.2, 9.7, 13.4]]
    for (index, seconds) in [8, 12, 18, 30, 16].enumerated() {
        try await TestClips.write(to: folder.appendingPathComponent("C00\(index + 1).mov"), frames: seconds * 24,
                                  width: 320, height: 180, fps: 24, moving: true,
                                  track: TestRecordings.claps(at: claps[index], seconds: Double(seconds)))
    }
    for (index, name, seconds, offset) in [(0, "C001.WAV", 8.2, 0.5), (1, "ZOOM0002.WAV", 12.1, -0.4)] {
        let heard = TestRecordings.claps(at: claps[index].map { $0 + offset }, seconds: seconds, loudness: 0.4,
                                         noise: 0.02, seed: 2)
        try TestRecordings.write(heard, to: folder.appendingPathComponent(name))
    }
    try TestRecordings.write([Float](repeating: 0, count: 18 * 48000),
                             to: folder.appendingPathComponent("ZOOM0003.WAV"))
    try TestRecordings.write(TestRecordings.claps(at: [0.7, 4.4, 7.9, 11.2, 14.8], seconds: 16, loudness: 0.4,
                                                  noise: 0.02, seed: 5, clap: 999),
                             to: folder.appendingPathComponent("C005.WAV"))
}
