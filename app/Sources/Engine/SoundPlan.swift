import CoreMedia

// Where the sound of each part of the film lies and how it starts and ends. The viewer and
// the export both work from this and from the composition it belongs to (invariant I2).
//
// A scene is what plays as one: a clip of the timeline, together with the clips after it that
// go on where it stops in the same file, as the parts of a split do. It gets one gain and has
// no crossfade inside.

/// The shortest ramp, so that no sound starts or stops with a click.
let clickFree = Int64(soundRate / 200)

/// A stretch in film samples over which sound rises or falls.
struct Ramp: Equatable, Sendable {
    let from: Int64
    let to: Int64
}

/// What one scene takes from its sound file.
struct SceneSound: Equatable, Sendable {
    let url: URL
    /// The sound track's range in its file, in seconds. Nothing outside it is read.
    let material: ClosedRange<Double>
    /// The file's time at the first picture of the scene. May lie outside the material.
    let start: Double
}

/// A scene before its cuts are known.
struct Scene: Sendable {
    let segments: [SegmentID]
    /// In film samples.
    let from: Int64
    let to: Int64
    /// The crossfade of the cut before it, in seconds.
    let crossfade: Double
    let sound: SceneSound?
}

struct SoundRun: Equatable, Sendable {
    let segments: [SegmentID]
    let from: Int64
    let to: Int64
    /// How far the sound is taken before `from` and after `to`, for the crossfades.
    var head: Int64 = 0
    var tail: Int64 = 0
    let sound: SceneSound?
    var entry: Ramp?
    var exit: Ramp?
    /// The ramp at that end runs over the neighbour's: the two sound at once.
    var entryOverlaps = false
    var exitOverlaps = false
    /// The composition track that holds it.
    var track = 0

    var start: Int64 { from - head }
    var end: Int64 { to + tail }

    /// The file's time at a film sample.
    func time(at sample: Int64) -> Double { (sound?.start ?? 0) + Double(sample - from) / Double(soundRate) }

    /// Where the file's sound begins and ends on the film, within the run.
    var audible: Range<Int64> {
        guard let sound else { return start..<start }
        let begins = from + Int64(((sound.material.lowerBound - sound.start) * Double(soundRate)).rounded())
        let ends = from + Int64(((sound.material.upperBound - sound.start) * Double(soundRate)).rounded())
        let low = min(max(start, begins), end)
        return low..<max(low, min(end, ends))
    }

    /// The stretch of the file between two film samples, cut to its material. Nil when there
    /// is none.
    func file(from: Int64, to: Int64) -> ClosedRange<Double>? {
        guard let sound else { return nil }
        let low = max(time(at: from), sound.material.lowerBound)
        let high = min(time(at: to), sound.material.upperBound)
        return high > low ? low...high : nil
    }
}

public struct SoundPlan: Equatable, Sendable {
    /// How many scenes there are.
    public var sceneCount: Int { runs.count }
    /// Where each scene lies on the film, in seconds.
    public var sceneSpans: [(from: Double, to: Double)] {
        runs.map { (Double($0.from) / Double(soundRate), Double($0.to) / Double(soundRate)) }
    }
    var runs: [SoundRun] = []
    var total: Int64 = 0
    var fadeIn: Int64 = 0
    var fadeOut: Int64 = 0
    public var levels = SoundLevels.off
    /// The composition's sound tracks, by the number a run names.
    var tracks: [CMPersistentTrackID] = []

    /// The crossfade at each cut between scenes as it is built, in samples: how far it
    /// reaches before and after the cut. Zero and zero where the two do not overlap.
    var crossfades: [(before: Int64, after: Int64)] {
        zip(runs, runs.dropFirst()).map { ($0.1.head, $0.0.tail) }
    }

    init() {}

    /// A crossfade is as long as both sides can give: the sound before the cut must go on
    /// in its file, the sound after it must begin before the cut, and a scene gives at most
    /// half of itself to each of its two cuts. A clip without sound gives silence. Where no
    /// overlap is left, one fades out up to the cut and the next fades in from it.
    init(scenes: [Scene], total: Int64, levels: SoundLevels) {
        self.total = total
        self.levels = levels
        fadeIn = min(samples(levels.fadeIn), total)
        fadeOut = min(samples(levels.fadeOut), total)
        runs = scenes.map { SoundRun(segments: $0.segments, from: $0.from, to: $0.to, sound: $0.sound) }
        for next in runs.indices.dropFirst() {
            let before = next - 1
            let cut = runs[next].from
            let wanted = samples(scenes[next].crossfade) / 2
            let room = min((runs[before].to - runs[before].from) / 2, (runs[next].to - runs[next].from) / 2)
            // What the file holds before the scene's first picture and after its last.
            func spare(_ run: SoundRun, _ seconds: (SceneSound) -> Double) -> Int64 {
                guard let sound = run.sound else { return wanted }
                return max(0, Int64((seconds(sound) * Double(soundRate)).rounded(.down)))
            }
            let reachBack = min(wanted, room, spare(runs[next]) { $0.start - $0.material.lowerBound })
            let reachOn = min(wanted, room, spare(runs[before]) { sound in
                sound.material.upperBound - runs[before].time(at: cut)
            })
            if reachBack + reachOn >= 2 * clickFree {
                runs[next].head = reachBack
                runs[before].tail = reachOn
                runs[next].entry = Ramp(from: cut - reachBack, to: cut + reachOn)
                runs[before].exit = runs[next].entry
                runs[next].entryOverlaps = true
                runs[before].exitOverlaps = true
            } else {
                let length = min(max(wanted, clickFree), room)
                runs[before].exit = Ramp(from: cut - length, to: cut)
                runs[next].entry = Ramp(from: cut, to: cut + length)
            }
        }
        // Two tracks hold runs that sound at once; without an overlap one is enough.
        var ends: [Int64] = [0, 0]
        for index in runs.indices where runs[index].sound != nil {
            let track = ends[0] <= runs[index].start ? 0 : 1
            runs[index].track = track
            ends[track] = runs[index].end
        }
    }

    private func samples(_ seconds: Double) -> Int64 { Int64((seconds * Double(soundRate)).rounded()) }

    /// The film's fades at a sample, 0 to 1.
    func filmFade(at sample: Double) -> Double {
        var gain = 1.0
        if sample < Double(fadeIn) { gain *= sin(max(0, sample) / Double(fadeIn) * .pi / 2) }
        let left = Double(total - 1) - sample
        // The last sample is exactly silent.
        if left < Double(fadeOut) { gain *= sin(max(0, left) / Double(fadeOut) * .pi / 2) }
        return gain
    }
}

/// The gain of each scene, as far as it is known.
public struct SoundMix: Equatable, Sendable {
    /// Linear, one per run.
    var gains: [Float]
    /// The highest peak of each run after its gain, 0 where it is not known.
    var peaks: [Float]
    /// What two overlapping scenes may reach together, 0 when the film is not levelled.
    var ceiling: Float
    /// Every scene was measured.
    public var complete: Bool
    /// What was found per run, for the checks: its own loudness, its true peak in dB before
    /// any gain, and whether a limit keeps it under what the levelling asks.
    public var scenes: [(loudness: Double?, peak: Double, gain: Double, held: Bool)] = []
    /// The integrated loudness the film then has, as far as the scenes' blocks tell.
    public var loudness: Double?

    /// The largest difference between the gains of two mixes of one plan, in dB.
    public func apart(from other: SoundMix) -> Double {
        guard gains.count == other.gains.count else { return .infinity }
        return zip(gains, other.gains).map { abs(20 * log10(Double($0 / $1))) }.max() ?? 0
    }

    public static func == (a: SoundMix, b: SoundMix) -> Bool {
        a.gains == b.gains && a.peaks == b.peaks && a.ceiling == b.ceiling && a.complete == b.complete
    }

    static func unity(_ count: Int) -> SoundMix {
        SoundMix(gains: Array(repeating: 1, count: count), peaks: Array(repeating: 0, count: count),
                 ceiling: 0, complete: true)
    }
}

/// The gain of one composition track over the film: the same numbers for the viewer's tap
/// and for the export's mixer.
struct Envelope: Sendable {
    let plan: SoundPlan
    let mix: SoundMix

    /// `count` gains from film sample `first`, `step` samples apart.
    func gains(track: Int, first: Double, step: Double, count: Int) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        let last = first + step * Double(count - 1)
        for (index, run) in plan.runs.enumerated() where run.track == track && run.sound != nil {
            let audible = run.audible
            guard Double(audible.upperBound) > first, Double(audible.lowerBound) <= last else { continue }
            let low = max(0, Int(((Double(audible.lowerBound) - first) / step).rounded(.up)))
            let high = min(count, Int(((Double(audible.upperBound) - first) / step).rounded(.up)))
            guard high > low else { continue }
            if steady(run, audible, from: first + step * Double(low), to: first + step * Double(high - 1)) {
                for at in low..<high { result[at] = mix.gains[index] }
            } else {
                for at in low..<high { result[at] = gain(index, audible, at: first + step * Double(at)) }
            }
        }
        return result
    }

    /// The part of a stretch's energy that the film keeps of one run, before its gain: the
    /// mean square of the film's fades, the cut's ramps and the edges of the file's sound.
    func kept(_ index: Int, from: Double, length: Double) -> Double {
        let run = plan.runs[index]
        let audible = run.audible
        let points = 16
        return (0..<points).reduce(0.0) { sum, point in
            let sample = from + length * (Double(point) + 0.5) / Double(points)
            guard sample >= Double(audible.lowerBound), sample < Double(audible.upperBound) else { return sum }
            let gain = Double(gain(index, audible, at: sample))
            return sum + gain * gain
        } / Double(points)
    }

    /// No ramp touches the stretch.
    private func steady(_ run: SoundRun, _ audible: Range<Int64>, from: Double, to: Double) -> Bool {
        let click = Double(clickFree)
        if let entry = run.entry, from < Double(entry.to) { return false }
        if let exit = run.exit, to >= Double(exit.from) { return false }
        if audible.lowerBound > run.start, from < Double(audible.lowerBound) + click { return false }
        if audible.upperBound < run.end, to > Double(audible.upperBound) - click { return false }
        return from >= Double(plan.fadeIn) && Double(plan.total - 1) - to >= Double(plan.fadeOut)
    }

    private func gain(_ index: Int, _ audible: Range<Int64>, at sample: Double) -> Float {
        let run = plan.runs[index]
        var gain = Double(mix.gains[index]) * plan.filmFade(at: sample)
        func place(_ ramp: Ramp) -> Double {
            min(max((sample + 0.5 - Double(ramp.from)) / Double(max(ramp.to - ramp.from, 1)), 0), 1)
        }
        /// Two sounds at once may not pass the ceiling: where equal power would, both are
        /// turned down together. No limiter, so nothing is reshaped.
        func held(_ own: Double, _ other: Double, _ neighbour: Int) -> Double {
            guard mix.ceiling > 0 else { return own }
            let reached = own * Double(mix.peaks[index]) + other * Double(mix.peaks[neighbour])
            return own / max(1, reached / Double(mix.ceiling))
        }
        if let ramp = run.entry, sample < Double(ramp.to) {
            if sample < Double(ramp.from) { return 0 }
            let x = place(ramp) * .pi / 2
            gain *= run.entryOverlaps ? held(sin(x), cos(x), index - 1) : sin(x)
        }
        if let ramp = run.exit, sample >= Double(ramp.from) {
            if sample >= Double(ramp.to) { return 0 }
            let x = place(ramp) * .pi / 2
            gain *= run.exitOverlaps ? held(cos(x), sin(x), index + 1) : cos(x)
        }
        // A file's sound that begins or ends inside the run does so without a click.
        if audible.lowerBound > run.start {
            gain *= min(1, max(0, sample - Double(audible.lowerBound)) / Double(clickFree))
        }
        if audible.upperBound < run.end {
            gain *= min(1, max(0, Double(audible.upperBound - 1) - sample) / Double(clickFree))
        }
        return Float(gain)
    }
}
