import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

public struct ClipInfo {
    public let asset: AVURLAsset
    public let video: AVAssetTrack
    public let audio: AVAssetTrack?
    public let timeRange: CMTimeRange
    public let frameDuration: CMTime
    public let frameCount: Int
    public let size: CGSize

    public init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("no video track in \(url.lastPathComponent)")
        }
        self.asset = asset
        self.video = video
        audio = try await asset.loadTracks(withMediaType: .audio).first
        let (timeRange, minimum, rate, size) = try await video.load(.timeRange, .minFrameDuration, .nominalFrameRate, .naturalSize)
        self.timeRange = timeRange
        self.size = size
        if minimum.isValid, minimum.seconds > 0 {
            frameDuration = minimum
        } else if rate > 0 {
            frameDuration = CMTime(value: 1000, timescale: CMTimeScale((Double(rate) * 1000).rounded()))
        } else {
            throw Failure("no frame rate in \(url.lastPathComponent)")
        }
        frameCount = Int((timeRange.duration.seconds / frameDuration.seconds).rounded())
    }
}

public struct CutRequest {
    public var a: URL
    public var b: URL
    /// nil: the first 48 frames, or the whole clip if it is shorter.
    public var rangeA: FrameRange?
    public var rangeB: FrameRange?
    public var lut: URL?
    public var wav: URL?
    public var offset: Double = 0

    public init(a: URL, b: URL) {
        self.a = a
        self.b = b
    }
}

/// A range of A followed by a range of B, playable and exportable.
public struct Cut {
    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let frameDuration: CMTime
    public let frameCount: Int
    public let size: CGSize
    public let hasAudio: Bool

    public var duration: CMTime { CMTimeMultiply(frameDuration, multiplier: Int32(frameCount)) }

    public init(_ request: CutRequest) async throws {
        let clips = [try await ClipInfo(request.a), try await ClipInfo(request.b)]
        let frameDuration = clips[0].frameDuration
        guard abs(clips[1].frameDuration.seconds - frameDuration.seconds) < 1e-6 else {
            throw Failure("A and B have different frame rates; this test does not convert rates")
        }
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure("cannot add a video track")
        }
        var audio: AVMutableCompositionTrack?
        func audioTrack() throws -> AVMutableCompositionTrack {
            if let audio { return audio }
            guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw Failure("cannot add an audio track")
            }
            audio = track
            return track
        }

        var frames = 0
        for (clip, wanted) in zip(clips, [request.rangeA, request.rangeB]) {
            let range = try (wanted ?? FrameRange(start: 0, end: min(48, clip.frameCount))).checked(clipFrames: clip.frameCount)
            let at = CMTimeMultiply(frameDuration, multiplier: Int32(frames))
            let source = CMTimeRange(
                start: clip.timeRange.start + CMTimeMultiply(frameDuration, multiplier: Int32(range.start)),
                duration: CMTimeMultiply(frameDuration, multiplier: Int32(range.count)))
            try video.insertTimeRange(source, of: clip.video, at: at)
            if request.wav == nil, let camera = clip.audio {
                let available = CMTimeRangeGetIntersection(source, otherRange: try await camera.load(.timeRange))
                if available.duration.seconds > 0 {
                    try audioTrack().insertTimeRange(available, of: camera, at: at + (available.start - source.start))
                }
            }
            frames += range.count
        }
        let total = CMTimeMultiply(frameDuration, multiplier: Int32(frames))

        if let url = request.wav {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw Failure("no audio in \(url.lastPathComponent)")
            }
            let length = try await track.load(.timeRange).duration.seconds
            guard let place = AudioPlacement(offset: request.offset, timelineDuration: total.seconds, wavDuration: length) else {
                throw Failure("offset \(request.offset) s leaves no part of the WAV on the cut")
            }
            func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48000) }
            try audioTrack().insertTimeRange(
                CMTimeRange(start: time(place.sourceStart), duration: time(place.duration)),
                of: track, at: time(place.timelineStart))
        }

        let lut = try request.lut.map { try Cube(contentsOf: $0) }
        self.composition = composition
        self.videoComposition = try await Cut.videoComposition(composition, size: clips[0].size, frameDuration: frameDuration, lut: lut)
        self.frameDuration = frameDuration
        self.frameCount = frames
        self.size = clips[0].size
        self.hasAudio = audio != nil
    }

    /// Colour handling: the Core Image context has no working colour space, so no
    /// conversion happens. The LUT receives the decoded R'G'B' code values as they are
    /// (camera log, if the decoder delivers log) and its output is tagged Rec.709.
    private static func videoComposition(
        _ composition: AVComposition, size: CGSize, frameDuration: CMTime, lut: Cube?
    ) async throws -> AVVideoComposition {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAh])
        let data = lut?.data
        let dimension = lut?.size ?? 0
        let result = try await AVMutableVideoComposition.videoComposition(
            with: composition,
            applyingCIFiltersWithHandler: { request in
                var image = request.sourceImage
                // B may have another size than A: fit it into A's frame.
                let extent = image.extent
                if extent.size != request.renderSize {
                    let scale = min(request.renderSize.width / extent.width, request.renderSize.height / extent.height)
                    image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                    image = image.transformed(by: CGAffineTransform(
                        translationX: (request.renderSize.width - image.extent.width) / 2 - image.extent.minX,
                        y: (request.renderSize.height - image.extent.height) / 2 - image.extent.minY))
                    image = image.composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: request.renderSize)))
                }
                if let data {
                    let filter = CIFilter.colorCube()
                    filter.inputImage = image
                    filter.cubeDimension = Float(dimension)
                    filter.cubeData = data
                    guard let output = filter.outputImage else {
                        request.finish(with: Failure("CIColorCube produced no image"))
                        return
                    }
                    image = output
                }
                request.finish(with: image, context: context)
            })
        result.renderSize = size
        result.frameDuration = frameDuration
        result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        result.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return result
    }

    /// H.264 (AVAssetExportPresetHighestQuality) in an MP4.
    public func export(to url: URL) async throws {
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw Failure("cannot create an export session")
        }
        session.videoComposition = videoComposition
        session.timeRange = CMTimeRange(start: .zero, duration: duration)
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .mp4)
    }
}
