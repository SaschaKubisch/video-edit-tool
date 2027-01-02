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
/// older file as it was. Cancelling the task stops it with `CancellationError`. An export in
/// which nothing moves for `exportStallLimit` seconds is ended with a failure that says so;
/// one that is slow and moves goes on for as long as it takes.
public func export(
    _ film: Film, to target: URL, protecting protected: [URL] = [], replace: Bool = false,
    partial: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil,
    freeSpace: (URL) -> Int64 = { Engine.freeSpace(at: $0) }, looks: LookFiles = .installed,
    meter: SoundMeter = .shared, measuring: (@Sendable (Double) -> Void)? = nil,
    stallLimit: Double = exportStallLimit
) async throws {
    try await export(film, to: target, protecting: protected, replace: replace, partial: partial,
                     progress: progress, freeSpace: freeSpace, looks: looks, meter: meter, measuring: measuring,
                     stallLimit: stallLimit, leavingOut: { _, _ in false })
}

/// Which samples of the picture to leave out, by frame and by whether it is the second read.
/// Only the tests leave any out.
typealias LeftOut = @Sendable (_ frame: Int, _ again: Bool) -> Bool

func export(
    _ film: Film, to target: URL, protecting protected: [URL] = [], replace: Bool = false,
    partial: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil,
    freeSpace: (URL) -> Int64 = { Engine.freeSpace(at: $0) }, looks: LookFiles = .installed,
    meter: SoundMeter = .shared, measuring: (@Sendable (Double) -> Void)? = nil,
    stallLimit: Double = exportStallLimit, compositor: (any AVVideoCompositing.Type)? = nil,
    leavingOut: @escaping LeftOut = { _, _ in false }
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

    let partial = partial ?? partialFile(for: target)
    let watch = ExportWatch()
    do {
        try await watched(watch, limit: stallLimit) {
            // Opening the clips of a long film takes a while: each one opened is progress.
            let composed = try await composition(for: film, looks: looks) { url, withSound in
                let clip = try await loadClipSource(url, withSound: withSound)
                watch.beat()
                return clip
            }
            watch.beat()
            // The film is written with measured levels only.
            try await meter.measure(composed.sound, watch: watch, progress: measuring)
            let mix = await meter.mix(for: composed.sound)
            guard mix.complete else { throw Failure("The sound levels could not be measured.") }
            watch.beat()
            try await write(composed, of: film, mix: mix, to: partial, watch: watch, progress: progress,
                            compositor: compositor, leavingOut: leavingOut)
        }
        // Here and not in the watched work: work that was given up never puts its file in place.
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

private func write(_ composed: FilmComposition, of film: Film, mix: SoundMix, to url: URL, watch: ExportWatch,
                   progress: (@Sendable (Double) -> Void)?, compositor: (any AVVideoCompositing.Type)?,
                   leavingOut: @escaping LeftOut) async throws {
    let size = film.size
    let reader = try AVAssetReader(asset: composed.composition)
    watch.reading(reader)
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
    var shown = composed.videoComposition ?? unchanged(videoTracks[0], of: film, pieces)
    // Only the tests put another one in, to make the reading stand.
    if let compositor, let other = shown.mutableCopy() as? AVMutableVideoComposition {
        other.customVideoCompositorClass = compositor
        shown = other
    }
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
        watch.reading(reader)
        let output = pictureOutput()
        reader.timeRange = CMTimeRange(start: film.rate.time(ofFrame: frames.lowerBound),
                                       duration: film.rate.time(ofFrame: frames.count))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("The film cannot be read.") }
        var found: [CMSampleBuffer] = []
        while let buffer = output.copyNextSampleBuffer() {
            watch.beat()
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
    var sound: SoundMixer?
    if !composed.sound.tracks.isEmpty {
        sound = try await SoundMixer(composed, mix: mix, watch: watch)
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
                    again: again, leavingOut: leavingOut, watch: watch)
    watch.onAbandon { pump.abandon() }
    try await pump.run()
    try await pump.finish()
    guard writer.status == .completed else { throw writer.error ?? Failure("The film could not be finished.") }
}

/// How many pictures a second read holds at most.
private let framesReadAgainAtOnce = 30

/// Moves pictures and sound from the reader to the writer, on a thread of its own: reading
/// a frame blocks, and blocking the threads of Swift's tasks can stop the whole app.
private final class Pump: @unchecked Sendable {
    private let reader: AVAssetReader
    private let pictures: AVAssetReaderOutput
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private var sound: SoundMixer?
    private let film: Film
    private let duration: CMTime
    private let progress: (@Sendable (Double) -> Void)?
    /// Reads a stretch of frames of the picture a second time.
    private let again: (Range<Int>) throws -> [CMSampleBuffer]
    private let leavingOut: LeftOut
    /// Pictures that wait for the writer, and the frame after the last one taken.
    private var ready: [CMSampleBuffer] = []
    private var next = 0
    /// Frames before this one are still to be read again, and the picture that came after them.
    private var gap = 0
    private var after: (buffer: CMSampleBuffer, frame: Int)?
    private var ended = false
    private let lock = NSLock()
    private var stopped = false
    /// Held while the writer is worked, so that it is never cancelled in the middle of it.
    private let writing = NSLock()
    private var finishing = false
    private let watch: ExportWatch

    init(reader: AVAssetReader, pictures: AVAssetReaderOutput, writer: AVAssetWriter, video: AVAssetWriterInput,
         audio: AVAssetWriterInput?, sound: SoundMixer?, film: Film, duration: CMTime,
         progress: (@Sendable (Double) -> Void)?, again: @escaping (Range<Int>) throws -> [CMSampleBuffer],
         leavingOut: @escaping LeftOut, watch: ExportWatch) {
        self.watch = watch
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

    /// Does one thing with the writer, unless the export was stopped: a writer that was
    /// cancelled takes nothing more.
    private func onWriter<Value>(_ body: () throws -> Value) throws -> Value {
        try writing.withLock {
            if cancelled { throw CancellationError() }
            return try body()
        }
    }

    private func cancelWriter() {
        if !finishing, writer.status == .writing { writer.cancelWriting() }
    }

    /// The export was given up while this may still wait somewhere. Cancels the writer,
    /// unless it is just being worked.
    func abandon() {
        guard writing.try() else { return }
        lock.withLock { stopped = true }
        cancelWriter()
        writing.unlock()
    }

    func finish() async throws {
        try onWriter { finishing = true }
        watch.beat()
        await writer.finishWriting()
    }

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
                            self.writing.withLock { self.cancelWriter() }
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
        while ready.isEmpty {
            if next < gap {
                try readAgain()
            } else if let came = after {
                (ready, next, after) = ([came.buffer], came.frame + 1, nil)
            } else if ended {
                break
            } else if let buffer = pictures.copyNextSampleBuffer() {
                watch.beat()
                guard buffer.imageBuffer != nil else {
                    log.noPicture(at: buffer.presentationTimeStamp, describeBare(buffer))
                    continue
                }
                let frame = film.rate.nearestFrame(to: buffer.presentationTimeStamp) ?? next
                if leavingOut(frame, false) { continue }
                gap = min(frame, film.frameCount)
                after = (buffer, frame)
            } else {
                ended = true
                if reader.status == .completed { gap = film.frameCount }
            }
        }
        return ready.isEmpty ? nil : ready.removeFirst()
    }

    /// The next stretch of a gap. A stretch at a time, since its pictures are held until
    /// the writer has taken them.
    private func readAgain() throws {
        let stretch = next..<min(gap, next + framesReadAgainAtOnce)
        let found = try again(stretch)
        let line = "The reader left out frames \(stretch.lowerBound) to \(stretch.upperBound - 1); "
            + "\(found.count) of \(stretch.count) came on a second read."
        Logger(subsystem: "local.video-edit", category: "export").notice("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        ready += found
        next = stretch.upperBound
    }

    private func move() throws {
        try onWriter { writer.startSession(atSourceTime: .zero) }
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
                        guard try onWriter({ video.append(buffer) }) else {
                            throw writer.error ?? Failure("A frame cannot be written.")
                        }
                        watch.beat()
                        frames += 1
                        progress?(min(Double(frames) / Double(film.frameCount), 1))
                    } else {
                        try onWriter { video.markAsFinished() }
                        videoDone = true
                    }
                }
                if !audioDone, let audio, audio.isReadyForMoreMediaData {
                    moved = true
                    if let (at, samples) = try sound?.next() {
                        let buffer = try sampleBuffer(samples, at: at, stereoFormat)
                        guard try onWriter({ audio.append(buffer) }) else {
                            throw writer.error ?? Failure("The sound cannot be written.")
                        }
                        watch.beat()
                    } else {
                        try onWriter { audio.markAsFinished() }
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
        try onWriter { writer.endSession(atSourceTime: duration) }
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

/// A block of the mixed sound as the writer takes it.
private func sampleBuffer(_ samples: [Float], at: Int64, _ format: CMAudioFormatDescription?) throws -> CMSampleBuffer {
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
            presentationTimeStamp: CMTime(value: at, timescale: 48000), packetDescriptions: nil,
            sampleBufferOut: &buffer)
    }
    guard let buffer else { throw Failure("The sound cannot be written.") }
    return buffer
}

private let stereoFormat: CMAudioFormatDescription? = {
    var stream = AudioStreamBasicDescription(
        mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
        mBitsPerChannel: 32, mReserved: 0)
    var made: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil,
                                   magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                   formatDescriptionOut: &made)
    return made
}()
