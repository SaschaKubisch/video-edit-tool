import AVFoundation
import VideoToolbox

/// One recording that opens: what the clip list shows and the composition needs.
public struct Clip: Equatable, Sendable {
    public let url: URL
    public let frameCount: Int
    public let rate: FrameRate
    public let width: Int
    public let height: Int
    public let hasAudio: Bool
    /// The size of the file, to know it again.
    public let bytes: Int64

    public init(url: URL, frameCount: Int, rate: FrameRate, width: Int, height: Int, hasAudio: Bool,
                bytes: Int64 = 0) {
        self.url = url
        self.frameCount = frameCount
        self.rate = rate
        self.width = width
        self.height = height
        self.hasAudio = hasAudio
        self.bytes = bytes
    }

    public var name: String { url.lastPathComponent }
    public var seconds: Double { Double(frameCount) / rate.perSecond }
}

/// Reads a clip's header. Throws when the file cannot be opened or its video cannot be decoded.
@Sendable public func openClip(_ url: URL) async throws -> Clip {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let video = try await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("The file has no video.")
    }
    let audio = try await asset.loadTracks(withMediaType: .audio)
    let playable = try await asset.load(.isPlayable)
    let (range, minimum, nominal, size, formats, decodable) = try await video.load(
        .timeRange, .minFrameDuration, .nominalFrameRate, .naturalSize, .formatDescriptions, .isDecodable)
    if let format = formats.first, decoderIsTurnedOff(format) {
        throw Failure("The decoder for this video is turned off.")
    }
    guard playable, decodable else { throw Failure("The file opens, but its video cannot be decoded.") }
    guard let rate = FrameRate(minimumFrameDuration: minimum, nominal: nominal) else {
        throw Failure("The video names no frame rate.")
    }
    let frameCount = Int((range.duration.seconds * rate.perSecond).rounded())
    guard frameCount > 0, size.width > 0, size.height > 0 else { throw Failure("The video is empty.") }
    // Through a link, the size is that of the file it leads to.
    let bytes = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    return Clip(url: url, frameCount: frameCount, rate: rate, width: Int(size.width), height: Int(size.height),
                hasAudio: !audio.isEmpty, bytes: Int64(bytes))
}

private func decoderIsTurnedOff(_ format: CMFormatDescription) -> Bool {
    do {
        _ = try VTVideoDecoderExtensionProperties(format)
        return false
    } catch {
        return (error as NSError).code == Int(kVTExtensionDisabledErr)
    }
}
