import Foundation
import simd
@testable import Engine
import TestClips

/// A 3D LUT file of `size` points whose colours `look` gives.
func cubeFile(in folder: TemporaryFolder, _ name: String, size: Int = 17,
              _ look: (SIMD3<Float>) -> SIMD3<Float>) throws -> URL {
    var lines = ["TITLE \"\(name)\"", "LUT_3D_SIZE \(size)"]
    let step = 1 / Float(size - 1)
    for blue in 0..<size {
        for green in 0..<size {
            for red in 0..<size {
                let c = look(SIMD3(Float(red), Float(green), Float(blue)) * step)
                lines.append("\(c.x) \(c.y) \(c.z)")
            }
        }
    }
    let url = folder.url.appendingPathComponent(name)
    try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    return url
}

/// What a camera writes into a log clip.
let logMetadata = ["viewing_gamma": "Blackmagic Design Film", "viewing_bmdgen": "5", "post_3dlut_mode": "Disabled"]

/// The same numbers on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        // SplitMix64.
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
