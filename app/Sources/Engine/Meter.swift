import Accelerate
import AVFoundation
import os

/// Measures the sound files and keeps what it measured, slice by slice of the file, so that
/// an edit asks only for what was never read. Reading is a stream on a thread of its own; of
/// a file no more than a few buffers are held.
public actor SoundMeter {
    public static let shared = SoundMeter()

    private struct Key: Hashable {
        let path: String
        let bytes: Int64
        let changed: Date
    }

    /// Slice number to slice; a number past the end of a file is there with nil.
    private var known: [Key: [Int: Slice?]] = [:]
    /// How many slices were read from files, for the tests.
    public private(set) var slicesRead = 0

    public init() {}

    private func key(_ url: URL) throws -> Key {
        let real = url.resolvingSymlinksInPath()
        let values = try URL(fileURLWithPath: real.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Key(path: real.path, bytes: Int64(values.fileSize ?? 0), changed: values.contentModificationDate ?? .distantPast)
    }

    /// The slices a run needs: those of its own sound and of what it gives to its crossfades.
    private func needed(_ run: SoundRun) -> (url: URL, origin: Double, slices: Range<Int>)? {
        guard let sound = run.sound, let file = run.file(from: run.start, to: run.end) else { return nil }
        let origin = sound.material.lowerBound
        let first = Int(((file.lowerBound - origin) * 10 + 1e-6).rounded(.down))
        let end = Int(((file.upperBound - origin) * 10 - 1e-6).rounded(.up))
        return (sound.url, origin, first..<max(end, first))
    }

    /// Measures what is not known yet. Cancelling the task stops it between two buffers; what
    /// was read stays known.
    public func measure(_ plan: SoundPlan, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try await measure(plan, watch: nil, progress: progress)
    }

    /// The same under an export's watching: every buffer read is progress.
    func measure(_ plan: SoundPlan, watch: ExportWatch?, progress: (@Sendable (Double) -> Void)?) async throws {
        var wanted: [Key: (url: URL, origin: Double, missing: IndexSet)] = [:]
        for run in plan.runs where plan.levels.levelled {
            guard let (url, origin, slices) = needed(run) else { continue }
            let key = try key(url)
            var entry = wanted[key] ?? (url, origin, IndexSet())
            for slice in slices where known[key]?[slice] == nil { entry.missing.insert(slice) }
            wanted[key] = entry
        }
        let all = wanted.values.reduce(0) { $0 + $1.missing.count }
        var done = 0
        for (key, entry) in wanted.sorted(by: { $0.key.path < $1.key.path }) {
            // Stretches that lie close are read in one go.
            var stretches: [Range<Int>] = []
            for range in entry.missing.rangeView {
                if let last = stretches.last, range.lowerBound - last.upperBound <= 20 {
                    stretches[stretches.count - 1] = last.lowerBound..<range.upperBound
                } else {
                    stretches.append(range)
                }
            }
            for stretch in stretches {
                // A minute at a time, so that progress shows and a stop keeps the work.
                for start in Swift.stride(from: stretch.lowerBound, to: stretch.upperBound, by: 600) {
                    try Task.checkCancellation()
                    let part = start..<min(start + 600, stretch.upperBound)
                    let found = try await slices(of: entry.url, origin: entry.origin, part, watch: watch)
                    for slice in part {
                        let at = slice - part.lowerBound
                        known[key, default: [:]][slice] = .some(at < found.count ? found[at] : nil)
                    }
                    slicesRead += found.count
                    done += part.count { entry.missing.contains($0) }
                    progress?(min(1, Double(done) / Double(max(all, 1))))
                }
            }
        }
    }

    /// The gains of the plan's scenes and the limiter's curve from what is known. A scene
    /// that is not measured keeps its level, and the result says it is not complete.
    ///
    /// Each scene gets the gain that brings it to the target, at most the largest gain; then
    /// one gain without that cap brings the film to the target, and the limiter takes what
    /// goes over half a dB under the peak limit (the AAC encoder moves peaks a little).
    public func mix(for plan: SoundPlan) -> SoundMix {
        var mix = SoundMix.unity(plan.runs.count)
        let levels = plan.levels
        guard levels.levelled else { return mix }
        let envelope = Envelope(plan: plan, mix: .unity(plan.runs.count))
        var film = FilmBlocks(total: Int(plan.total))
        var scenes = [(loudness: Double?, peak: Double, gain: Double, held: Bool)](
            repeating: (nil, -.infinity, 0, false), count: plan.runs.count)
        var measured = Set<Int>()

        for (index, run) in plan.runs.enumerated() {
            guard let (url, origin, range) = needed(run), let key = try? key(url) else {
                if run.sound != nil && run.file(from: run.start, to: run.end) != nil { mix.complete = false }
                continue
            }
            // The run's short blocks in a row; silence past the end of the file.
            var blocks = [SIMD2<Float>](repeating: .zero, count: range.count * sliceBlocks)
            var energies: [Double] = []
            var peak: Float = 0
            let core = run.file(from: run.from, to: run.to)
            var whole = true
            for (place, number) in range.enumerated() {
                guard let entry = known[key]?[number] else { whole = false; break }
                guard let slice = entry else { continue }
                blocks.replaceSubrange(place * sliceBlocks..<(place + 1) * sliceBlocks, with: slice.blocks)
                peak = max(peak, slice.peak)
                // A slice belongs to the scene its middle lies in.
                if let core, core.contains(origin + (Double(number) + 0.5) / 10) { energies.append(slice.energy) }
            }
            guard whole else {
                mix.complete = false
                continue
            }
            measured.insert(index)
            // A scene without a loudness of its own, silent or under 400 ms, is not levelled.
            let own = integratedLoudness(gatingBlocks(energies).map { ($0, 1) })
            let gain = own.map { min(levels.target - $0, levels.maxGain) } ?? 0
            scenes[index] = (own, 20 * log10(Double(peak)), gain,
                             own.map { levels.target - $0 > levels.maxGain + 0.05 } ?? false)
            add(run, index, blocks, origin: origin + Double(range.lowerBound) / 10,
                gain: Float(pow(10, gain / 20)), envelope, to: &film)
        }

        // Half a dB under the limit: the AAC encoder moves peaks a little.
        let ceiling = Float(pow(10, (levels.peak - 0.5) / 20))
        var gain = 0.0
        if mix.complete {
            let found = film.levelled(target: levels.target, ceiling: ceiling)
            (gain, mix.limiter, mix.loudness) = (found.gain, found.curve, found.loudness)
            mix.shortfall = shortfall(found.loudness, gain: found.gain, target: levels.target)
        } else {
            // Nothing goes over the ceiling meanwhile either.
            mix.limiter = film.curve(gain: 1, ceiling: ceiling)
            mix.loudness = film.loudness(gain: 1, curve: mix.limiter)
        }
        for index in measured {
            scenes[index].gain += gain
            mix.gains[index] = Float(pow(10, scenes[index].gain / 20))
        }
        mix.scenes = scenes
        return mix
    }

    private func shortfall(_ loudness: Double?, gain: Double, target: Double) -> String? {
        guard let loudness else {
            return "The film has no sound above -70 LUFS over 0.4 s: it is left as it is."
        }
        guard abs(loudness - target) > 0.5 else { return nil }
        let why = gain >= FilmBlocks.mostGain
            ? "it is turned up by \(Int(FilmBlocks.mostGain)) dB, the most"
            : "the limiter takes away what more gain would add"
        return String(format: "The film reaches %.1f LUFS, not %.1f: ", loudness, target) + why + "."
    }

    /// Adds a run's blocks to the film's, each where it sounds, under a crossfade too.
    private func add(_ run: SoundRun, _ index: Int, _ blocks: [SIMD2<Float>], origin: Double, gain: Float,
                     _ envelope: Envelope, to film: inout FilmBlocks) {
        let audible = run.audible
        let low = max(audible.lowerBound, 0), high = min(audible.upperBound, Int64(film.total))
        guard high > low else { return }
        let length = Double(blockSamples)
        for block in Int(low) / blockSamples...Int(high - 1) / blockSamples {
            let from = max(Int64(block * blockSamples), low)
            let to = min(Int64((block + 1) * blockSamples), high)
            // The envelope without gains: its mean square and its largest over the part.
            var square: Float = 1, top: Float = 1
            if !envelope.steady(run, audible, from: Double(from), to: Double(to - 1)) {
                let step = Double(to - 1 - from) / 4
                let points = (0..<5).map { envelope.gain(index, audible, at: Double(from) + step * Double($0)) }
                square = (points[0] * points[0] + 4 * points[2] * points[2] + points[4] * points[4]) / 6
                top = points.max()!
            }
            // Where the part lies in the run's blocks, in samples.
            let start = (run.time(at: from) - origin) * Double(soundRate), end = start + Double(to - from)
            var energy: Float = 0, peak: Float = 0
            let first = max(Int((start / length).rounded(.down)), 0)
            let last = min(Int((end / length).rounded(.down)), blocks.count - 1)
            if first <= last {
                for number in first...last {
                    let over = min(end, Double(number + 1) * length) - max(start, Double(number) * length)
                    if over > 0 { energy += blocks[number].x * Float(over / length) }
                }
            }
            // A peak between the samples is found a little later than its samples.
            let early = max(Int(((start - 2) / length).rounded(.down)), 0)
            let late = min(Int(((end + 32) / length).rounded(.down)), blocks.count - 1)
            if early <= late {
                for number in early...late { peak = max(peak, blocks[number].y) }
            }
            film.energy[block] += energy * square * gain * gain
            film.peak[block] += peak * top * gain
        }
    }

    /// Every slice of a file's first sound, for the check against another meter.
    func slices(ofWhole url: URL) async throws -> [Slice] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let range = try await track.load(.timeRange)
        return try await slices(of: url, origin: range.start.seconds, 0..<Int((range.duration.seconds * 10).rounded(.up)))
    }

    /// The slices `range` of a file, counted from `origin`. Fewer at the end of the file.
    private func slices(of url: URL, origin: Double, _ range: Range<Int>,
                        watch: ExportWatch? = nil) async throws -> [Slice] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw Failure("\(url.lastPathComponent) has no sound to measure.")
        }
        // Half a second before, for the filters to settle.
        let lead = min(range.lowerBound, 5)
        let from = origin + Double(range.lowerBound - lead) / 10
        let count = (range.count + lead) * sliceSamples
        let stopped = OSAllocatedUnfairLock(initialState: false)
        nonisolated(unsafe) let reading = (asset, track)  // only read, and only on the thread below
        let found: [Slice] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                let thread = Thread {
                    done.resume(with: Result {
                        try read(reading.0, reading.1, from: from, samples: count, watch: watch) { stopped.withLock { $0 } }
                    })
                }
                thread.qualityOfService = .utility
                thread.start()
            }
        } onCancel: {
            stopped.withLock { $0 = true }
        }
        return Array(found.dropFirst(lead))
    }
}

private func read(_ asset: AVAsset, _ track: AVAssetTrack, from: Double, samples: Int,
                  watch: ExportWatch?, stopped: () -> Bool) throws -> [Slice] {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: soundOutput)
    let start = CMTime(seconds: from, preferredTimescale: CMTimeScale(soundRate))
    reader.timeRange = CMTimeRange(start: start, duration: CMTime(value: Int64(samples), timescale: CMTimeScale(soundRate)))
    reader.add(output)
    watch?.reading(reader)
    guard reader.startReading() else { throw reader.error ?? Failure("The sound cannot be measured.") }
    var meter = SliceMeter()
    var at = 0
    while at < samples, let buffer = output.copyNextSampleBuffer() {
        watch?.beat()
        if stopped() {
            reader.cancelReading()
            throw CancellationError()
        }
        guard buffer.numSamples > 0 else { continue }
        try autoreleasepool {
            var (left, right) = try stereo(buffer)
            let offset = Int(CMTimeConvertScale(buffer.presentationTimeStamp - start, timescale: CMTimeScale(soundRate),
                                                method: .roundHalfAwayFromZero).value)
            if offset > at {
                let gap = [Float](repeating: 0, count: min(offset, samples) - at)
                meter.add(gap, gap)
                at += gap.count
            }
            let skip = min(max(at - offset, 0), left.count)
            let take = min(left.count - skip, samples - at)
            guard take > 0 else { return }
            left = Array(left[skip..<skip + take])
            right = Array(right[skip..<skip + take])
            meter.add(left, right)
            at += take
        }
    }
    guard reader.status != .failed else { throw reader.error ?? Failure("The sound cannot be measured.") }
    meter.finish()
    return meter.slices
}
