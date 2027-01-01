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
    /// The frames do not follow each other at one step, as in most screen recordings of
    /// macOS. `rate` is then the pace of its quick stretches and `frameCount` its length in
    /// frames of that pace. Each picture is still shown at its own time.
    public let variable: Bool

    public init(url: URL, frameCount: Int, rate: FrameRate, width: Int, height: Int, hasAudio: Bool,
                bytes: Int64 = 0, variable: Bool = false) {
        self.url = url
        self.frameCount = frameCount
        self.rate = rate
        self.width = width
        self.height = height
        self.hasAudio = hasAudio
        self.bytes = bytes
        self.variable = variable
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
    // Blackmagic RAW has one rate; its reader is not asked for more than it has to give.
    let varying = url.pathExtension.lowercased() == "braw" ? nil : try await varyingRate(of: video)
    let shown = varying ?? rate
    let length = range.duration.seconds * shown.perSecond
    guard length.isFinite, length < Double(Clip.most) else { throw Failure("The video names no length.") }
    // A varying clip ends where its last picture ends, which may be inside a frame.
    let frameCount = Int(varying == nil ? length.rounded() : (length + 0.001).rounded(.down))
    guard frameCount > 0, size.width > 0, size.height > 0 else { throw Failure("The video is empty.") }
    // Through a link, the size is that of the file it leads to.
    let bytes = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    return Clip(url: url, frameCount: frameCount, rate: shown, width: Int(size.width), height: Int(size.height),
                hasAudio: !audio.isEmpty, bytes: Int64(bytes), variable: varying != nil)
}

/// Nil when every picture of the track starts at its place of an even step, within a
/// quarter of the step. Else the pace of the quick stretches: the step that one picture in
/// ten is shorter than, as one of the usual rates where it is near one, at most 60.
/// Only the index of the file is walked, no picture is decoded.
private func varyingRate(of track: AVAssetTrack) async throws -> FrameRate? {
    guard try await track.load(.canProvideSampleCursors),
          let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
    while cursor.stepInPresentationOrder(byCount: -1) == -1 {}
    var times = [cursor.presentationTimeStamp.seconds]
    while cursor.stepInPresentationOrder(byCount: 1) == 1 { times.append(cursor.presentationTimeStamp.seconds) }
    guard times.count > 2 else { return nil }
    let first = times[0], step = (times[times.count - 1] - first) / Double(times.count - 1)
    guard times.indices.contains(where: { abs(times[$0] - first - Double($0) * step) > step / 4 }) else { return nil }
    let steps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0 }.sorted()
    guard !steps.isEmpty else { return nil }
    let pace = min(1 / steps[steps.count / 10], 60)
    let usual = [FrameRate(24000, 1001), FrameRate(24, 1), FrameRate(25, 1), FrameRate(30000, 1001),
                 FrameRate(30, 1), FrameRate(50, 1), FrameRate(60000, 1001), FrameRate(60, 1)]
    let near = usual.min { abs($0.perSecond - pace) < abs($1.perSecond - pace) }!
    return abs(near.perSecond - pace) < pace * 0.02 ? near : FrameRate(max(1, Int(pace.rounded())), 1)
}

private func decoderIsTurnedOff(_ format: CMFormatDescription) -> Bool {
    do {
        _ = try VTVideoDecoderExtensionProperties(format)
        return false
    } catch {
        return (error as NSError).code == Int(kVTExtensionDisabledErr)
    }
}
