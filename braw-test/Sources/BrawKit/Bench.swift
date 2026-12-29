import AVFoundation

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// First frame: open the file and decode one frame (AVAssetReader, BGRA).
/// Sequential: decode every frame, up to `limit`. Seeks: AVAssetImageGenerator, zero tolerance.
public func bench(_ url: URL, limit: Int = 500) async throws -> [String] {
    let clock = ContinuousClock()
    func seconds(_ d: Duration) -> Double { d / .seconds(1) }

    let start = clock.now
    let clip = try await ClipInfo(url)
    var decoded = (0, 0)
    try decodeFrames(clip.asset, track: clip.video) { buffer, _ in
        decoded = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        return false
    }
    let firstFrame = seconds(clock.now - start)

    var frames = 0
    let sequential = try clock.measure {
        try decodeFrames(clip.asset, track: clip.video) { _, _ in frames += 1; return frames < limit }
    }

    let generator = AVAssetImageGenerator(asset: clip.asset)
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var random = SeededGenerator(state: 1)
    var seeks: [Double] = []
    for _ in 0..<20 {
        let frame = Int.random(in: 0..<max(clip.frameCount, 1), using: &random)
        let time = clip.timeRange.start + CMTimeMultiply(clip.frameDuration, multiplier: Int32(frame))
        let begin = clock.now
        _ = try await generator.image(at: time)
        seeks.append(seconds(clock.now - begin))
    }
    let sorted = seeks.sorted()
    return [
        "clip: \(url.lastPathComponent), \(Int(clip.size.width))x\(Int(clip.size.height)), \(clip.frameCount) frames, \(String(format: "%.3f", 1 / clip.frameDuration.seconds)) fps",
        "decoded size: \(decoded.0)x\(decoded.1)",
        String(format: "time to first frame: %.1f ms", firstFrame * 1000),
        String(format: "sequential decode: %d frames in %.3f s = %.1f fps", frames, seconds(sequential), Double(frames) / seconds(sequential)),
        String(format: "20 random seeks: total %.3f s, median %.1f ms, max %.1f ms", seeks.reduce(0, +), (sorted[9] + sorted[10]) / 2 * 1000, sorted[19] * 1000),
    ]
}
