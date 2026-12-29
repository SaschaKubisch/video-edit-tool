import AVFoundation
import VideoToolbox

/// About the data rate of an exported picture, and of its sound, in bits per second.
public let exportVideoBitRate = 45_000_000
public let exportSoundBitRate = 256_000

/// Writes the film to `target` as H.264 and AAC in an MP4, frame by frame, at the film's
/// size and rate. The picture and sound are those of `composition(for:)`, which the viewer
/// plays too (invariant I2). The originals are only read.
///
/// The film is written under a temporary name beside `target` and renamed when it is
/// complete, so a stopped export leaves nothing that could be taken for the film.
public func export(
    _ film: Film, to target: URL, progress: (@Sendable (Double) -> Void)? = nil
) async throws {
    let composed = try await composition(for: film)
    let partial = target.deletingLastPathComponent()
        .appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).partial.mp4")
    do {
        try await write(composed, of: film, to: partial, progress: progress)
        try FileManager.default.moveItem(at: partial, to: target)
    } catch {
        try? FileManager.default.removeItem(at: partial)
        throw error
    }
}

private func write(_ composed: FilmComposition, of film: Film, to url: URL,
                   progress: (@Sendable (Double) -> Void)?) async throws {
    let size = film.size
    let reader = try AVAssetReader(asset: composed.composition)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

    // The picture always comes through a video composition: read from the composition
    // track alone, a cut of one-frame clips gave one frame less than the film has.
    let videoTracks = try await composed.composition.loadTracks(withMediaType: .video)
    let pictures = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ])
    pictures.videoComposition = composed.videoComposition ?? unchanged(videoTracks[0], of: film, composed.duration)
    pictures.alwaysCopiesSampleData = false
    reader.add(pictures)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: exportVideoBitRate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoExpectedSourceFrameRateKey: Int(film.rate.perSecond.rounded()),
        ],
    ])
    video.expectsMediaDataInRealTime = false
    writer.add(video)

    var mix: AVAssetReaderAudioMixOutput?
    var audio: AVAssetWriterInput?
    let soundTracks = try await composed.composition.loadTracks(withMediaType: .audio)
    if !soundTracks.isEmpty {
        let output = AVAssetReaderAudioMixOutput(audioTracks: soundTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        mix = output
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: exportSoundBitRate,
        ])
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        audio = input
    }

    guard reader.startReading() else { throw reader.error ?? Failure("The film cannot be read.") }
    guard writer.startWriting() else { throw writer.error ?? Failure("The file cannot be written.") }
    do {
        writer.startSession(atSourceTime: .zero)
        var frames = 0
        var videoDone = false, audioDone = audio == nil
        var sound = mix.map { Stereo(from: $0, until: composed.duration) }
        // Each input takes data when it is ready, so that the file stays interleaved.
        while !(videoDone && audioDone) {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? Failure("Writing the film stopped.") }
            var moved = false
            if !videoDone, video.isReadyForMoreMediaData {
                moved = true
                if let buffer = pictures.copyNextSampleBuffer() {
                    guard buffer.imageBuffer != nil else { continue }
                    guard video.append(buffer) else { throw writer.error ?? Failure("A frame cannot be written.") }
                    frames += 1
                    progress?(min(Double(frames) / Double(film.frameCount), 1))
                } else {
                    video.markAsFinished()
                    videoDone = true
                }
            }
            if !audioDone, let audio, audio.isReadyForMoreMediaData {
                moved = true
                if let buffer = try sound?.next() {
                    guard audio.append(buffer) else { throw writer.error ?? Failure("The sound cannot be written.") }
                } else {
                    audio.markAsFinished()
                    audioDone = true
                }
            }
            if !moved { try await Task.sleep(for: .milliseconds(2)) }
        }
        guard reader.status == .completed else { throw reader.error ?? Failure("Reading the film stopped.") }
        guard frames == film.frameCount else {
            throw Failure("The export has \(frames) frames, the film \(film.frameCount).")
        }
        writer.endSession(atSourceTime: composed.duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("The film could not be finished.") }
    } catch {
        reader.cancelReading()
        if writer.status == .writing { writer.cancelWriting() }
        throw error
    }
}

/// A video composition that changes nothing: for a film whose clips all have its size.
private func unchanged(_ track: AVAssetTrack, of film: Film, _ duration: CMTime) -> AVVideoComposition {
    let result = AVMutableVideoComposition()
    result.renderSize = CGSize(width: film.size.width, height: film.size.height)
    result.frameDuration = film.rate.time(ofFrame: 1)
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
    instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: track)]
    result.instructions = [instruction]
    return result
}

private let sampleRate: CMTimeScale = 48000

/// The composition's sound as one unbroken stretch of stereo from the start of the film to
/// its end: where no clip has sound, silence.
private struct Stereo {
    private let output: AVAssetReaderOutput
    private let format: CMAudioFormatDescription?
    private let end: Int64
    private var at: Int64 = 0
    private var ended = false

    init(from output: AVAssetReaderOutput, until duration: CMTime) {
        self.output = output
        end = CMTimeConvertScale(duration, timescale: sampleRate, method: .roundHalfAwayFromZero).value
        var stream = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
            mBitsPerChannel: 32, mReserved: 0)
        var made: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &made)
        format = made
    }

    mutating func next() throws -> CMSampleBuffer? {
        while at < end {
            if !ended {
                if let buffer = output.copyNextSampleBuffer() {
                    guard buffer.numSamples > 0 else { continue }
                    return try take(buffer)
                }
                ended = true
            }
            return try silence(until: min(end, at + 4096))
        }
        return nil
    }

    /// The buffer's samples, cut off at the end of the film.
    private mutating func take(_ buffer: CMSampleBuffer) throws -> CMSampleBuffer {
        var samples = try floats(buffer)
        samples = Array(samples.prefix(Int(end - at) * 2))
        return try made(samples)
    }

    private mutating func silence(until: Int64) throws -> CMSampleBuffer {
        try made([Float](repeating: 0, count: Int(until - at) * 2))
    }

    private func floats(_ buffer: CMSampleBuffer) throws -> [Float] {
        guard let block = buffer.dataBuffer else { throw Failure("The sound cannot be read.") }
        var values = [Float](repeating: 0, count: block.dataLength / 4)
        try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
        return values
    }

    private mutating func made(_ samples: [Float]) throws -> CMSampleBuffer {
        let count = samples.count / 2, bytes = samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                           customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                           flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        var buffer: CMSampleBuffer?
        if let block, let format {
            _ = samples.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                              dataLength: bytes)
            }
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
                presentationTimeStamp: CMTime(value: at, timescale: sampleRate), packetDescriptions: nil,
                sampleBufferOut: &buffer)
        }
        guard let buffer else { throw Failure("The sound cannot be written.") }
        at += Int64(count)
        return buffer
    }
}
