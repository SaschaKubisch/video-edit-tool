import AVFoundation

/// A folder under the system's temporary directory, removed when released.
public final class TemporaryFolder: Sendable {
    public let url: URL

    public init(in parent: URL = FileManager.default.temporaryDirectory) throws {
        url = parent.appendingPathComponent("video-edit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Generated clips whose frames carry a known colour, so a frame number can be read back.
public enum TestClips {
    /// RGB of a frame: the red level names the frame, repeating every 50 frames.
    public static func colour(_ frame: Int) -> SIMD3<Int> { SIMD3(30 + 4 * (frame % 50), 64, 128) }

    struct Failed: Error { let what: String }

    /// The colour of the outermost columns of a clip written with `edges`: a sixteenth of
    /// the width on each side, so that a test can see whether the sides were cropped.
    public static let edge = SIMD3(220, 220, 40)

    /// ProRes 422 in a .mov, H.264 in a .mp4, or `codec`, with Rec.709 tags. `sound` gives one loudness
    /// (0 to 1) per channel: each channel holds a tone of 480 Hz at 48 kHz, linear PCM.
    /// With `moving`, a white bar also moves across, so that no two frames look alike.
    /// `track` gives the samples of one channel at 48 kHz instead of the tones.
    /// `metadata` are `mdta` keys of the movie, as a camera writes them. Without `tagged`
    /// the video names no colour space.
    ///
    /// `frameDuration` gives a rate `fps` cannot name, such as 1001/30000 s. `times` gives
    /// each frame its own time, for a varying frame rate, and then the length is `end`.
    /// With `numbered`, the frame's number stands in the picture (`numberCells`).
    /// `turn` is the track's transform, as a phone held sideways writes it: the picture is
    /// stored as it is drawn here. `marked` puts a white square into its top left corner, to
    /// see which way up it is shown. With `still`, every frame has the picture of the first.
    public static func write(to url: URL, frames: Int, width: Int, height: Int, fps: Int,
                             edges: Bool = false, sound: [Double] = [], moving: Bool = false, track: [Float]? = nil,
                             metadata: [String: String] = [:], tagged: Bool = true,
                             frameDuration: CMTime? = nil, times: [CMTime]? = nil, end: CMTime? = nil,
                             numbered: Bool = false, turn: CGAffineTransform? = nil, trackChannels: Int = 1,
                             marked: Bool = false, codec: AVVideoCodecType? = nil, still: Bool = false) async throws {
        let step = frameDuration ?? CMTime(value: 1, timescale: Int32(fps))
        let frames = times?.count ?? frames
        func time(_ frame: Int) -> CMTime {
            times?[frame] ?? CMTime(value: Int64(frame) * step.value, timescale: step.timescale)
        }
        let length = end ?? time(frames)
        try? FileManager.default.removeItem(at: url)
        let mp4 = url.pathExtension.lowercased() == "mp4"
        let writer = try AVAssetWriter(outputURL: url, fileType: mp4 ? .mp4 : .mov)
        var settings: [String: Any] = [
            AVVideoCodecKey: codec ?? (mp4 ? .h264 : .proRes422),
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        if tagged {
            settings[AVVideoColorPropertiesKey] = [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        writer.metadata = metadata.sorted { $0.key < $1.key }.map { key, value in
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = key as NSString
            item.value = value as NSString
            return item
        }
        // The movie keeps the times exactly only in a time scale that holds them.
        if frameDuration != nil || times != nil { input.mediaTimeScale = time(1).timescale }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        if let turn { input.transform = turn }
        writer.add(input)
        let channels = track == nil ? sound.count : trackChannels
        let samples = channels == 0 ? nil : try soundInput(channels: channels)
        if let samples { writer.add(samples.0) }
        guard writer.startWriting() else { throw writer.error ?? Failed(what: "cannot write \(url.path)") }
        writer.startSession(atSourceTime: .zero)
        // The sound goes in first, whole: the clips are a few seconds long.
        if let samples {
            let count = Int((length.seconds * 48000).rounded())
            let buffer = try tone(sound, track: track, trackChannels: trackChannels, count: count, format: samples.1)
            guard samples.0.append(buffer) else { throw writer.error ?? Failed(what: "cannot append sound") }
            samples.0.markAsFinished()
        }
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
            guard let buffer = made else { throw Failed(what: "no pixel buffer") }
            let rgb = colour(still ? 0 : frame)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let p = base + y * row + x * 4
                    let c = edges && (x < width / 16 || x >= width - width / 16) ? edge : rgb
                    p[0] = UInt8(c.z); p[1] = UInt8(c.y); p[2] = UInt8(c.x); p[3] = 255
                }
            }
            if marked {
                for y in 0..<height / 4 { memset(base + y * row, 255, width / 4 * 4) }
            }
            if moving {
                let left = frame * 16 % (width - 32)
                for y in 0..<height { memset(base + y * row + left * 4, 255, 32 * 4) }
            }
            if numbered {
                for (bit, cell) in numberCells(width: width, height: height).enumerated() {
                    let level: Int32 = frame >> bit & 1 == 1 ? 235 : 20
                    for y in cell.y { memset(base + y * row + cell.x.lowerBound * 4, level, cell.x.count * 4) }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            if tagged {
                CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            }
            guard adaptor.append(buffer, withPresentationTime: time(frame)) else {
                throw writer.error ?? Failed(what: "cannot append frame \(frame)")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: length)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed(what: "writing \(url.path) failed") }
    }

    /// Where the bits of a frame's number lie in a picture of this size, the lowest first:
    /// twelve cells in a row below the middle, inside the half that a cut of the sides keeps.
    public static func numberCells(width: Int, height: Int) -> [(x: Range<Int>, y: Range<Int>)] {
        (0..<12).map { bit in
            let left = width * (26 + 4 * bit) / 100, right = width * (30 + 4 * bit) / 100
            return (left..<right, height * 60 / 100..<height * 72 / 100)
        }
    }

    static func soundInput(channels: Int) throws -> (AVAssetWriterInput, CMAudioFormatDescription) {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)
        var stream = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(channels * 2), mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels * 2),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 16, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: MemoryLayout<AudioChannelLayout>.size,
                                       layout: &layout, magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &format)
        guard let format else { throw Failed(what: "no sound format") }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        return (input, format)
    }

    static func tone(_ sound: [Double], track: [Float]?, trackChannels: Int = 1, count: Int,
                             format: CMAudioFormatDescription) throws -> CMSampleBuffer {
        var values = [Int16]()
        values.reserveCapacity(count * max(sound.count, 1))
        for index in 0..<count {
            if let track {
                // In the first channel; the others are silent, as on a camera file.
                values.append(Int16(max(-1, min(1, index < track.count ? track[index] : 0)) * 32767))
                values += repeatElement(0, count: trackChannels - 1)
                continue
            }
            let wave = sin(Double(index) * 2 * .pi * 480 / 48000)
            for loudness in sound { values.append(Int16(wave * loudness * 32767)) }
        }
        var block: CMBlockBuffer?
        let bytes = values.count * 2
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard let block else { throw Failed(what: "no sound buffer") }
        _ = values.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &buffer)
        guard let buffer else { throw Failed(what: "no sound sample") }
        return buffer
    }
}
