import Accelerate
import AVFoundation
import MediaToolbox

// The two users of a sound plan: the export reads the composition's sound tracks and mixes
// them here; the viewer's player runs a tap on each of the same tracks.

/// What a reader of sound gives: 48 kHz float, in the channels the file has.
nonisolated(unsafe) let soundOutput: [String: Any] = [
    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: soundRate,
    AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
    AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
]

/// Any channel count as stereo: the odd channels (1, 3, ...) go left, the even ones right,
/// added up; one channel alone goes to both sides. Not held within full scale here.
func stereo(_ buffer: CMSampleBuffer) throws -> (left: [Float], right: [Float]) {
    guard let block = buffer.dataBuffer,
          let channels = buffer.formatDescription?.audioStreamBasicDescription.map({ Int($0.mChannelsPerFrame) }),
          channels > 0 else { throw Failure("The sound cannot be read.") }
    var values = [Float](repeating: 0, count: block.dataLength / 4)
    try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
    let count = values.count / channels
    var sides = [[Float](repeating: 0, count: count), [Float](repeating: 0, count: count)]
    values.withUnsafeBufferPointer { all in
        for channel in 0..<channels {
            vDSP_vadd(all.baseAddress! + channel, channels, sides[channel % 2], 1, &sides[channel % 2], 1, vDSP_Length(count))
        }
    }
    return (sides[0], channels == 1 ? sides[0] : sides[1])
}

/// One scene's sound from its composition track, asked for in order.
private struct RunReader {
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var held: (start: Int64, left: [Float], right: [Float])?
    private var ended = false

    init(_ asset: AVAsset, _ track: AVAssetTrack, from: Int64, to: Int64, watch: ExportWatch?) throws {
        reader = try AVAssetReader(asset: asset)
        watch?.reading(reader)
        output = AVAssetReaderTrackOutput(track: track, outputSettings: soundOutput)
        reader.timeRange = CMTimeRange(start: CMTime(value: from, timescale: CMTimeScale(soundRate)),
                                       duration: CMTime(value: to - from, timescale: CMTimeScale(soundRate)))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? Failure("The sound cannot be read.") }
    }

    /// Writes what the track has from film sample `from` on into `left` and `right`.
    mutating func read(from: Int64, _ left: inout [Float], _ right: inout [Float]) throws {
        let end = from + Int64(left.count)
        while true {
            if let piece = held {
                let low = max(piece.start, from), high = min(piece.start + Int64(piece.left.count), end)
                if high > low {
                    for sample in low..<high {
                        left[Int(sample - from)] = piece.left[Int(sample - piece.start)]
                        right[Int(sample - from)] = piece.right[Int(sample - piece.start)]
                    }
                }
                if piece.start + Int64(piece.left.count) > end { return }
                held = nil
            }
            if ended { return }
            guard let buffer = output.copyNextSampleBuffer() else {
                if reader.status == .failed { throw reader.error ?? Failure("The sound cannot be read.") }
                ended = true
                return
            }
            guard buffer.numSamples > 0 else { continue }
            let sides = try stereo(buffer)
            let start = CMTimeConvertScale(buffer.presentationTimeStamp, timescale: CMTimeScale(soundRate),
                                           method: .roundHalfAwayFromZero).value
            held = (start, sides.left, sides.right)
        }
    }

    func stop() { reader.cancelReading() }
}

/// The film's sound as one unbroken stretch of stereo from its start to its end, as the
/// export writes it. Where no scene has sound, silence. Apple's own mixer gives up on a
/// camera file with 16 channels, so the scenes are mixed here.
struct SoundMixer {
    private let asset: AVAsset
    private let tracks: [AVAssetTrack]
    private let envelope: Envelope
    private var open: [Int: RunReader] = [:]
    /// The export's watching, which cancels the readers when nothing moves.
    private let watch: ExportWatch?
    private(set) var at: Int64 = 0

    init(_ composed: FilmComposition, mix: SoundMix, watch: ExportWatch? = nil) async throws {
        self.watch = watch
        asset = composed.composition
        let found = try await composed.composition.loadTracks(withMediaType: .audio)
        tracks = composed.sound.tracks.compactMap { id in found.first { $0.trackID == id } }
        envelope = Envelope(plan: composed.sound, mix: mix)
    }

    /// The next block, nil after the film's end: interleaved left and right.
    mutating func next() throws -> (start: Int64, samples: [Float])? {
        let plan = envelope.plan
        guard at < plan.total else { return nil }
        let count = Int(min(4096, plan.total - at)), end = at + Int64(count)
        var mixed = [Float](repeating: 0, count: count * 2)
        for (index, run) in plan.runs.enumerated() where run.sound != nil && tracks.indices.contains(run.track) {
            guard run.start < end, run.end > at else {
                if run.end <= at { open.removeValue(forKey: index)?.stop() }
                continue
            }
            var reader = try open[index]
                ?? RunReader(asset, tracks[run.track], from: max(run.start, 0), to: min(run.end, plan.total),
                             watch: watch)
            var left = [Float](repeating: 0, count: count), right = left
            try reader.read(from: at, &left, &right)
            open[index] = reader
            // Only this run's stretch of the block: the track's other runs have their own.
            let low = Int(max(run.start - at, 0)), high = Int(min(run.end - at, Int64(count)))
            let gains = envelope.gains(track: run.track, first: Double(at + Int64(low)), step: 1, count: high - low)
            for sample in low..<high {
                mixed[sample * 2] += left[sample] * gains[sample - low]
                mixed[sample * 2 + 1] += right[sample] * gains[sample - low]
            }
        }
        var low: Float = -1, high: Float = 1
        vDSP_vclip(mixed, 1, &low, &high, &mixed, 1, vDSP_Length(mixed.count))
        defer { at = end }
        return (at, mixed)
    }
}

/// What the viewer's tap hands to the player, for the tests: the film sample of the first
/// value and both sides.
typealias SoundHeard = @Sendable (_ track: Int, _ first: Double, _ step: Double, _ left: [Float], _ right: [Float]) -> Void

private final class TapState {
    let envelope: Envelope
    let track: Int
    let heard: SoundHeard?
    var rate = Double(soundRate)
    var interleaved = false
    var channels = 2

    init(_ envelope: Envelope, _ track: Int, _ heard: SoundHeard?) {
        (self.envelope, self.track, self.heard) = (envelope, track, heard)
    }
}

private func state(_ tap: MTAudioProcessingTap) -> TapState {
    Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
}

extension FilmComposition {
    /// The plan's gains on the composition's own tracks, for the player (and any reader that
    /// mixes with Apple's mixer).
    func audioMix(_ mix: SoundMix, heard: SoundHeard? = nil) -> AVAudioMix? {
        guard !sound.tracks.isEmpty else { return nil }
        let envelope = Envelope(plan: sound, mix: mix)
        let result = AVMutableAudioMix()
        result.inputParameters = sound.tracks.enumerated().compactMap { number, id in
            guard let track = composition.tracks.first(where: { $0.trackID == id }) else { return nil }
            let parameters = AVMutableAudioMixInputParameters(track: track)
            parameters.audioTapProcessor = makeTap(TapState(envelope, number, heard))
            return parameters
        }
        return result
    }
}

private func makeTap(_ held: TapState) -> MTAudioProcessingTap? {
    var callbacks = MTAudioProcessingTapCallbacks(
        version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(held).toOpaque(),
        init: { _, info, storage in storage.pointee = info },
        finalize: { tap in Unmanaged<TapState>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
        prepare: { tap, _, format in
            let held = state(tap), format = format.pointee
            held.rate = format.mSampleRate
            held.channels = Int(format.mChannelsPerFrame)
            held.interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        },
        unprepare: nil,
        process: { tap, frames, _, list, framesOut, flags in
            var range = CMTimeRange()
            guard MTAudioProcessingTapGetSourceAudio(tap, frames, list, flags, &range, framesOut) == noErr else { return }
            apply(state(tap), list, count: framesOut.pointee, at: range.start)
        })
    var tap: MTAudioProcessingTap?
    // Before the player's own effects the times are the composition's, to the sample.
    let status = MTAudioProcessingTapCreate(nil, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
    return status == noErr ? tap : nil
}

/// Multiplies the buffers by the plan's gains, and brings more than two channels to stereo in
/// the first two, as the export does.
private func apply(_ held: TapState, _ list: UnsafeMutablePointer<AudioBufferList>, count: Int, at time: CMTime) {
    let buffers = UnsafeMutableAudioBufferListPointer(list)
    let channels = held.channels, stride = held.interleaved ? channels : 1
    guard count > 0, channels > 0, buffers.count > 0 else { return }
    func channel(_ index: Int) -> UnsafeMutablePointer<Float>? {
        if held.interleaved { return buffers[0].mData.map { $0.assumingMemoryBound(to: Float.self) + index } }
        return index < buffers.count ? buffers[index].mData?.assumingMemoryBound(to: Float.self) : nil
    }
    let step = Double(soundRate) / held.rate
    let first = time.isNumeric ? time.seconds * Double(soundRate) : -Double(count) * step
    // On the grid of the export's samples where the rates are the same.
    let start = step == 1 ? first.rounded() : first
    var gains = held.envelope.gains(track: held.track, first: start, step: step, count: count)
    if channels > 2 {
        for extra in 2..<channels {
            guard let from = channel(extra), let into = channel(extra % 2) else { continue }
            vDSP_vadd(from, stride, into, stride, into, stride, vDSP_Length(count))
            vDSP_vclr(from, stride, vDSP_Length(count))
        }
    }
    for index in 0..<min(channels, 2) {
        guard let samples = channel(index) else { continue }
        vDSP_vmul(samples, stride, &gains, 1, samples, stride, vDSP_Length(count))
    }
    if let heard = held.heard, let left = channel(0) {
        let right = channels > 1 ? channel(1) ?? left : left
        heard(held.track, start, step, (0..<count).map { left[$0 * stride] }, (0..<count).map { right[$0 * stride] })
    }
}
