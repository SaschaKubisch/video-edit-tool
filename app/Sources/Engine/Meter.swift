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
                    let found = try await slices(of: entry.url, origin: entry.origin, part)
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

    /// The gains of the plan's scenes from what is known. A scene that is not measured keeps
    /// its level, and the result says it is not complete.
    public func mix(for plan: SoundPlan) -> SoundMix {
        var mix = SoundMix.unity(plan.runs.count)
        let levels = plan.levels
        guard levels.levelled else { return mix }
        // Half a dB under the limit: the AAC encoder moves peaks a little.
        let limit = levels.peak - 0.5
        mix.ceiling = Float(pow(10, limit / 20))

        // What of each run is left in the film, by 100 ms of film time: for the film's loudness.
        let envelope = Envelope(plan: plan, mix: .unity(plan.runs.count))
        let slot = Double(sliceSamples)
        let slots = Int(plan.total) / sliceSamples

        struct Measured {
            var inFilm: [(slot: Int, energy: Double)] = []
            var peak: Float = 0
            var own: Double?
        }
        var found = [Measured?](repeating: nil, count: plan.runs.count)
        for (index, run) in plan.runs.enumerated() {
            guard let (url, origin, range) = needed(run), let key = try? key(url) else {
                if run.sound != nil && run.file(from: run.start, to: run.end) != nil { mix.complete = false }
                continue
            }
            var measured = Measured()
            var energies: [Double] = []
            let core = run.file(from: run.from, to: run.to)
            var whole = true
            for number in range {
                guard let entry = known[key]?[number] else { whole = false; break }
                guard let slice = entry else { continue }
                measured.peak = max(measured.peak, slice.peak)
                // A slice belongs to the scene its middle lies in.
                let middle = origin + (Double(number) + 0.5) / 10
                if let core, core.contains(middle) { energies.append(slice.energy) }
                // In the film it counts wherever it sounds, under a crossfade too.
                let at = Double(run.from) + (origin + Double(number) / 10 - run.time(at: run.from)) * Double(soundRate)
                let energy = slice.energy * envelope.kept(index, from: at, length: slot)
                guard energy > 0 else { continue }
                // Shared between the two slots it lies over.
                let first = Int((at / slot).rounded(.down))
                let over = at / slot - Double(first)
                measured.inFilm.append((first, energy * (1 - over)))
                measured.inFilm.append((first + 1, energy * over))
            }
            guard whole else {
                mix.complete = false
                continue
            }
            measured.own = integratedLoudness(gatingBlocks(energies).map { ($0, 1) })
            found[index] = measured
        }

        // The gain that holds a scene to the limits, whatever the film asks for.
        let highest = found.map { measured -> Double in
            guard let measured, measured.peak > 0 else { return levels.maxGain }
            return min(levels.maxGain, limit - 20 * log10(Double(measured.peak)))
        }
        func gains(film: Double) -> [Double] {
            found.indices.map { index in
                guard let measured = found[index] else { return 0 }
                // A scene without a loudness of its own, silent or under 400 ms, is not levelled.
                let scene = measured.own.map { levels.target - $0 } ?? 0
                return min(scene + film, highest[index])
            }
        }
        func filmLoudness(_ gains: [Double]) -> Double? {
            var sum = [Double](repeating: 0, count: slots)
            for (index, measured) in found.enumerated() {
                let power = pow(10, gains[index] / 10)
                for part in measured?.inFilm ?? [] where sum.indices.contains(part.slot) {
                    sum[part.slot] += part.energy * power
                }
            }
            return integratedLoudness(gatingBlocks(sum).map { ($0, 1) })
        }
        // The film as a whole to the target too: one more gain, as far as each scene's limits
        // let it through. The film's loudness comes from the measured slices, so nothing is
        // read again.
        var film = 0.0
        if mix.complete {
            for _ in 0..<40 {
                guard let loudness = filmLoudness(gains(film: film)), abs(levels.target - loudness) > 0.01 else { break }
                film = min(max(film + levels.target - loudness, -60), 60)
            }
        }
        let chosen = gains(film: film)
        for (index, gain) in chosen.enumerated() where found[index] != nil {
            mix.gains[index] = Float(pow(10, gain / 20))
            mix.peaks[index] = found[index]!.peak * mix.gains[index]
        }
        mix.scenes = found.indices.map { index in
            let measured = found[index]
            let wanted = (measured?.own.map { levels.target - $0 } ?? 0) + film
            return (measured?.own, 20 * log10(Double(measured?.peak ?? 0)), chosen[index],
                    measured != nil && chosen[index] < wanted - 0.05)
        }
        mix.loudness = filmLoudness(chosen)
        return mix
    }

    /// Every slice of a file's first sound, for the check against another meter.
    func slices(ofWhole url: URL) async throws -> [Slice] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let range = try await track.load(.timeRange)
        return try await slices(of: url, origin: range.start.seconds, 0..<Int((range.duration.seconds * 10).rounded(.up)))
    }

    /// The slices `range` of a file, counted from `origin`. Fewer at the end of the file.
    private func slices(of url: URL, origin: Double, _ range: Range<Int>) async throws -> [Slice] {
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
                        try read(reading.0, reading.1, from: from, samples: count) { stopped.withLock { $0 } }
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
                  stopped: () -> Bool) throws -> [Slice] {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: soundOutput)
    let start = CMTime(seconds: from, preferredTimescale: CMTimeScale(soundRate))
    reader.timeRange = CMTimeRange(start: start, duration: CMTime(value: Int64(samples), timescale: CMTimeScale(soundRate)))
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure("The sound cannot be measured.") }
    var meter = SliceMeter()
    var at = 0
    while at < samples, let buffer = output.copyNextSampleBuffer() {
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
