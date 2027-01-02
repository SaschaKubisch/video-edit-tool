import AVFoundation
import VideoToolbox
import os

/// About the data rate of an exported picture, and of its sound, in bits per second.
public let exportVideoBitRate = 45_000_000
public let exportSoundBitRate = 256_000

/// Writes the film to `target` as H.264 and AAC in an MP4, frame by frame, at the film's
/// size and rate. The picture and sound are those of `composition(for:)`, which the viewer
/// plays too (invariant I2). The originals are only read.
///
/// Nothing is written when the target is refused (`refusal(for:of:protecting:)`), exists
/// without `replace`, or the volume has too little free space. The film is written to
/// `partial`, a temporary name beside the target, and renamed when it is complete, so a
/// stopped or failed export leaves nothing that could be taken for the film, and leaves an
/// older file as it was. Cancelling the task stops it with `CancellationError`.
public func export(
    _ film: Film, to target: URL, protecting protected: [URL] = [], replace: Bool = false,
    partial: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil,
    freeSpace: (URL) -> Int64 = { Engine.freeSpace(at: $0) }, looks: LookFiles = .installed
) async throws {
    try await export(film, to: target, protecting: protected, replace: replace, partial: partial,
                     progress: progress, freeSpace: freeSpace, looks: looks, leavingOut: { _, _ in false })
}

/// Which samples of the picture to leave out, by frame and by whether it is the second read.
/// Only the tests leave any out.
typealias LeftOut = @Sendable (_ frame: Int, _ again: Bool) -> Bool

func export(
    _ film: Film, to target: URL, protecting protected: [URL] = [], replace: Bool = false,
    partial: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil,
    freeSpace: (URL) -> Int64 = { Engine.freeSpace(at: $0) }, looks: LookFiles = .installed,
    leavingOut: @escaping LeftOut
) async throws {
    let files = FileManager.default
    if let reason = refusal(for: target, of: film, protecting: protected) { throw Failure(reason) }
    let exists = files.fileExists(atPath: target.path)
    guard replace || !exists else { throw Failure("\(target.lastPathComponent) exists already.") }
    let folder = target.deletingLastPathComponent()
    let needed = exportBytes(film), free = freeSpace(folder)
    guard free >= needed + spaceLeftOver else {
        func words(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
        throw Failure("The film needs about \(words(needed + spaceLeftOver)) and only \(words(free)) are free.")
    }

    let composed = try await composition(for: film, looks: looks)
    let partial = partial ?? partialFile(for: target)
    do {
        try await write(composed, of: film, to: partial, progress: progress, leavingOut: leavingOut)
        try Task.checkCancellation()
        if exists {
            _ = try files.replaceItemAt(target, withItemAt: partial)
        } else {
            try files.moveItem(at: partial, to: target)
        }
    } catch {
        try? files.removeItem(at: partial)
        throw error
    }
}

/// A new temporary name for an export to `target`: hidden, and not ending like a film.
public func partialFile(for target: URL) -> URL {
    target.deletingLastPathComponent()
        .appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).partial")
}

/// Kept free on the volume besides the film.
private let spaceLeftOver: Int64 = 200_000_000

private func write(_ composed: FilmComposition, of film: Film, to url: URL,
                   progress: (@Sendable (Double) -> Void)?, leavingOut: @escaping LeftOut) async throws {
    let size = film.size
    let reader = try AVAssetReader(asset: composed.composition)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)

    var at = 0
    let pieces = film.segments.map { segment in
        defer { at += segment.count }
        return CMTimeRange(start: film.rate.time(ofFrame: at), duration: film.rate.time(ofFrame: segment.count))
    }

    // The picture always comes through a video composition with one instruction for each
    // piece of the film. Without the second half, a piece that shows the same source frame
    // as the piece before it gets no picture of its own: a cut of two copies of a one-frame
    // clip came out with one frame. Apple's export preset loses it the same way.
    let videoTracks = try await composed.composition.loadTracks(withMediaType: .video)
    let shown = composed.videoComposition ?? unchanged(videoTracks[0], of: film, pieces)
    func pictureOutput() -> AVAssetReaderVideoCompositionOutput {
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        output.videoComposition = shown
        output.alwaysCopiesSampleData = false
        return output
    }
    let pictures = pictureOutput()
    reader.add(pictures)
    // The same composition once more, for a stretch the first read left out.
    let again: (Range<Int>) throws -> [CMSampleBuffer] = { frames in
        let reader = try AVAssetReader(asset: composed.composition)
        let output = pictureOutput()
        reader.timeRange = CMTimeRange(start: film.rate.time(ofFrame: frames.lowerBound),
                                       duration: film.rate.time(ofFrame: frames.count))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("The film cannot be read.") }
        var found: [CMSampleBuffer] = []
        while let buffer = output.copyNextSampleBuffer() {
            let frame = film.rate.nearestFrame(to: buffer.presentationTimeStamp)
            // In order and each once: the writer takes nothing else.
            guard buffer.imageBuffer != nil, let frame, frames.contains(frame), !leavingOut(frame, true),
                  frame > found.last.flatMap({ film.rate.nearestFrame(to: $0.presentationTimeStamp) }) ?? -1
            else { continue }
            found.append(buffer)
        }
        guard reader.status == .completed else { throw reader.error ?? Failure("Reading the film stopped.") }
        return found
    }
    // A constant rate where the encoder takes one: asked for as an average, it gave 16 to 37
    // Mbit/s on real clips. Small pictures are encoded in software, which takes no constant
    // rate, and AVFoundation ends the app when given a setting it does not take.
    func settings(_ rate: String) -> [String: Any] {
        [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                rate: exportVideoBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(film.rate.perSecond.rounded()),
            ] as [String: Any],
        ]
    }
    let constant = settings(kVTCompressionPropertyKey_ConstantBitRate as String)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings:
        writer.canApply(outputSettings: constant, forMediaType: .video) ? constant : settings(AVVideoAverageBitRateKey))
    video.expectsMediaDataInRealTime = false
    writer.add(video)

    var audio: AVAssetWriterInput?
    var sound: Stereo?
    let soundTracks = try await composed.composition.loadTracks(withMediaType: .audio)
    if !soundTracks.isEmpty {
        sound = Stereo(of: soundTracks, in: composed.composition, pieces: pieces)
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
    let pump = Pump(reader: reader, pictures: pictures, writer: writer, video: video, audio: audio,
                    sound: sound, film: film, duration: composed.duration, progress: progress,
                    again: again, leavingOut: leavingOut)
    try await pump.run()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Failure("The film could not be finished.") }
}

/// Moves pictures and sound from the reader to the writer, on a thread of its own: reading
/// a frame blocks, and blocking the threads of Swift's tasks can stop the whole app.
private final class Pump: @unchecked Sendable {
    private let reader: AVAssetReader
    private let pictures: AVAssetReaderOutput
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private var sound: Stereo?
    private let film: Film
    private let duration: CMTime
    private let progress: (@Sendable (Double) -> Void)?
    /// Reads a stretch of frames of the picture a second time.
    private let again: (Range<Int>) throws -> [CMSampleBuffer]
    private let leavingOut: LeftOut
    /// Pictures that wait for the writer, and the frame after the last one taken.
    private var ready: [CMSampleBuffer] = []
    private var next = 0
    private var ended = false
    private let lock = NSLock()
    private var stopped = false

    init(reader: AVAssetReader, pictures: AVAssetReaderOutput, writer: AVAssetWriter, video: AVAssetWriterInput,
         audio: AVAssetWriterInput?, sound: Stereo?, film: Film, duration: CMTime,
         progress: (@Sendable (Double) -> Void)?, again: @escaping (Range<Int>) throws -> [CMSampleBuffer],
         leavingOut: @escaping LeftOut) {
        self.again = again
        self.leavingOut = leavingOut
        self.reader = reader
        self.pictures = pictures
        self.writer = writer
        self.video = video
        self.audio = audio
        self.sound = sound
        self.film = film
        self.duration = duration
        self.progress = progress
    }

    private var cancelled: Bool { lock.withLock { stopped } }

    /// Returns when everything is appended. Cancelling the task stops it between two frames.
    func run() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                DispatchQueue(label: "export", qos: .userInitiated).async {
                    done.resume(with: Result {
                        do {
                            try self.move()
                        } catch {
                            self.reader.cancelReading()
                            if self.writer.status == .writing { self.writer.cancelWriting() }
                            throw error
                        }
                    })
                }
            }
        } onCancel: {
            lock.withLock { stopped = true }
        }
    }

    /// The next picture for the file, nil after the last. Where the reader left frames out,
    /// they are read once more and come in their place; what does not come then stays
    /// missing, and the count at the end stops the export.
    private func picture(_ log: inout FrameLog) throws -> CMSampleBuffer? {
        while ready.isEmpty, !ended {
            guard let buffer = pictures.copyNextSampleBuffer() else {
                ended = true
                if reader.status == .completed { try readAgain(upTo: film.frameCount) }
                break
            }
            guard buffer.imageBuffer != nil else {
                log.noPicture(at: buffer.presentationTimeStamp, describeBare(buffer))
                continue
            }
            let frame = film.rate.nearestFrame(to: buffer.presentationTimeStamp) ?? next
            if leavingOut(frame, false) { continue }
            try readAgain(upTo: min(frame, film.frameCount))
            next = frame + 1
            ready.append(buffer)
        }
        return ready.isEmpty ? nil : ready.removeFirst()
    }

    private func readAgain(upTo frame: Int) throws {
        guard frame > next else { return }
        let found = try again(next..<frame)
        let line = "The reader left out frames \(next) to \(frame - 1); \(found.count) of \(frame - next) came on a second read."
        Logger(subsystem: "local.video-edit", category: "export").notice("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        ready += found
        next = frame
    }

    private func move() throws {
        writer.startSession(atSourceTime: .zero)
        var frames = 0
        var log = FrameLog(rate: film.rate)
        var videoDone = false, audioDone = audio == nil
        // Each input takes data when it is ready, so that the file stays interleaved.
        while !(videoDone && audioDone) {
            if cancelled { throw CancellationError() }
            guard writer.status == .writing else { throw writer.error ?? Failure("Writing the film stopped.") }
            var moved = false
            try autoreleasepool {
                if !videoDone, video.isReadyForMoreMediaData {
                    moved = true
                    if let buffer = try picture(&log) {
                        log.picture(at: buffer.presentationTimeStamp)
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
            }
            if !moved { Thread.sleep(forTimeInterval: 0.002) }
        }
        guard reader.status == .completed else { throw reader.error ?? Failure("Reading the film stopped.") }
        guard frames == film.frameCount else {
            throw Failure("The export has \(frames) frames, the film \(film.frameCount). \(log.missing(of: film.frameCount))")
        }
        writer.endSession(atSourceTime: duration)
    }
}

/// A video composition that changes nothing: for a film whose clips all have its size.
private func unchanged(_ track: AVAssetTrack, of film: Film, _ pieces: [CMTimeRange]) -> AVVideoComposition {
    let result = AVMutableVideoComposition()
    result.renderSize = CGSize(width: film.size.width, height: film.size.height)
    result.frameDuration = film.rate.time(ofFrame: 1)
    result.instructions = pieces.map { piece in
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = piece
        instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: track)]
        return instruction
    }
    return result
}

/// The composition's sound as one unbroken stretch of stereo from the start of the film to
/// its end: where no clip has sound, silence.
///
/// Each segment is read on its own, in the channels its clip has, and mixed here: the odd
/// channels (1, 3, ...) go left, the even ones right, added up and held within full scale;
/// one channel alone goes to both sides. Apple's mixer gives up on a camera file with 16
/// channels, and adding up keeps the level when only some channels carry sound.
private struct Stereo {
    private let tracks: [AVAssetTrack]
    private let asset: AVAsset
    private let pieces: [CMTimeRange]
    private let format: CMAudioFormatDescription?
    /// The next piece to open, and the one being read.
    private var index = 0
    private var reading: (reader: AVAssetReader, output: AVAssetReaderTrackOutput)?
    /// Where the piece being read ends, and how far the sound is written, in samples.
    private var end: Int64 = 0
    private var at: Int64 = 0
    /// Samples read that begin after `at`: silence goes before them.
    private var waiting: (start: Int64, samples: [Float])?

    /// Each piece has its sound on one of the `tracks`, the one of its number of channels.
    init(of tracks: [AVAssetTrack], in asset: AVAsset, pieces: [CMTimeRange]) {
        self.tracks = tracks
        self.asset = asset
        self.pieces = pieces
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
        while true {
            if at >= end {
                reading?.reader.cancelReading()
                reading = nil
                waiting = nil
                guard index < pieces.count else { return nil }
                try open(pieces[index])
                index += 1
                continue
            }
            if let held = waiting {
                if held.start > at { return try silence(until: min(held.start, end, at + 4096)) }
                waiting = nil
                // Cut off what lies before `at` or after the end of the piece.
                let skip = Int(at - held.start) * 2
                guard skip < held.samples.count else { continue }
                return try made(Array(held.samples[skip...].prefix(Int(end - at) * 2)))
            }
            guard let buffer = reading?.output.copyNextSampleBuffer() else {
                if let reader = reading?.reader, reader.status == .failed {
                    throw reader.error ?? Failure("The sound cannot be read.")
                }
                return try silence(until: min(end, at + 4096))
            }
            guard buffer.numSamples > 0 else { continue }
            waiting = (sample(buffer.presentationTimeStamp), try stereo(buffer))
        }
    }

    private func sample(_ time: CMTime) -> Int64 {
        CMTimeConvertScale(time, timescale: sampleRate, method: .roundHalfAwayFromZero).value
    }

    private mutating func open(_ piece: CMTimeRange) throws {
        end = sample(piece.end)
        // The track with most of the piece: a neighbour's sound may reach in by a rounded tick.
        // A piece without sound is on none, and any track then gives its silence.
        func held(_ track: AVAssetTrack) -> Double {
            ((track as? AVCompositionTrack)?.segments ?? []).filter { !$0.isEmpty }.reduce(0) {
                $0 + CMTimeRangeGetIntersection($1.timeMapping.target, otherRange: piece).duration.seconds
            }
        }
        let track = tracks.max { held($0) < held($1) }!
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Int(sampleRate),
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.timeRange = CMTimeRange(start: nearestSample(piece.start), end: nearestSample(piece.end))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("The sound cannot be read.") }
        reading = (reader, output)
    }

    private func stereo(_ buffer: CMSampleBuffer) throws -> [Float] {
        guard let block = buffer.dataBuffer,
              let channels = buffer.formatDescription?.audioStreamBasicDescription.map({ Int($0.mChannelsPerFrame) }),
              channels > 0 else { throw Failure("The sound cannot be read.") }
        var values = [Float](repeating: 0, count: block.dataLength / 4)
        try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
        var mixed = [Float](repeating: 0, count: values.count / channels * 2)
        for index in 0..<values.count / channels {
            var left: Float = 0, right: Float = 0
            for channel in 0..<channels {
                if channel % 2 == 0 { left += values[index * channels + channel] }
                else { right += values[index * channels + channel] }
            }
            if channels == 1 { right = left }
            mixed[index * 2] = max(-1, min(1, left))
            mixed[index * 2 + 1] = max(-1, min(1, right))
        }
        return mixed
    }

    private mutating func silence(until: Int64) throws -> CMSampleBuffer {
        try made([Float](repeating: 0, count: Int(until - at) * 2))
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
