import AVFoundation

/// Decodes the video track frame by frame as BGRA. Return false from `body` to stop.
public func decodeFrames(_ asset: AVAsset, track: AVAssetTrack, _ body: (CVPixelBuffer, CMTime) -> Bool) throws {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure("cannot start decoding") }
    while let sample = output.copyNextSampleBuffer() {
        guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
        if !body(buffer, CMSampleBufferGetPresentationTimeStamp(sample)) {
            reader.cancelReading()
            return
        }
    }
    if reader.status == .failed { throw reader.error ?? Failure("decoding failed") }
}

/// RGB of the centre pixel, 0...255.
public func centrePixel(_ buffer: CVPixelBuffer) -> SIMD3<Int> {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let p = base + CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
        + CVPixelBufferGetWidth(buffer) / 2 * 4
    return SIMD3(Int(p[2]), Int(p[1]), Int(p[0]))
}

public struct OutputCheck: CustomStringConvertible {
    public let frames: Int
    public let size: CGSize
    public let duration: Double
    public let codec: String
    public let hasAudio: Bool

    public init(_ url: URL) async throws {
        let clip = try await ClipInfo(url)
        var count = 0
        try decodeFrames(clip.asset, track: clip.video) { _, _ in count += 1; return true }
        frames = count
        size = clip.size
        duration = try await clip.asset.load(.duration).seconds
        codec = try await clip.video.load(.formatDescriptions).first.map { fourCC($0.mediaSubType.rawValue) } ?? "?"
        hasAudio = clip.audio != nil
    }

    public var description: String {
        "frames \(frames), size \(Int(size.width))x\(Int(size.height)), duration \(String(format: "%.3f", duration)) s, codec \(codec), audio \(hasAudio ? "yes" : "no")"
    }

    /// Empty when the output matches the cut.
    public func problems(expected cut: Cut) -> [String] {
        var out: [String] = []
        if frames != cut.frameCount { out.append("frames \(frames), expected \(cut.frameCount)") }
        if size != cut.size { out.append("size \(size), expected \(cut.size)") }
        // AAC packets can run past the last video frame, hence the tolerance.
        if abs(duration - cut.duration.seconds) > 0.05 { out.append("duration \(duration), expected \(cut.duration.seconds)") }
        if hasAudio != cut.hasAudio { out.append("audio \(hasAudio), expected \(cut.hasAudio)") }
        if codec != "avc1" { out.append("codec \(codec), expected avc1") }
        return out
    }
}
