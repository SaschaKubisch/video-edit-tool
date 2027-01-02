import AVFoundation

/// A picture the player handed out for display: which film frame, and where the player's
/// clock stood when it was there.
public struct FrameArrival: Sendable {
    public let frame: Int
    public let time: Double

    public init(frame: Int, time: Double) {
        self.frame = frame
        self.time = time
    }
}

/// What became of the frames `from` through `through`. A frame that never arrived is dropped.
/// A frame that arrived more than half a frame's duration after it was due is late.
public struct PlaybackTally: Sendable {
    public let expected: Int
    public let shown: Int
    public let dropped: [Int]
    public let late: [Int]
    public let worstDelayMs: Double

    public init(_ arrivals: [FrameArrival], from: Int, through: Int, rate: FrameRate) {
        var first: [Int: Double] = [:]
        for arrival in arrivals where arrival.frame >= from && arrival.frame <= through {
            first[arrival.frame] = min(first[arrival.frame] ?? .infinity, arrival.time)
        }
        let delays = first.map { (frame: $0.key, delay: $0.value - Double($0.key) / rate.perSecond) }
        expected = max(through - from + 1, 0)
        shown = first.count
        dropped = expected > 0 ? (from...through).filter { first[$0] == nil } : []
        late = delays.filter { $0.delay > 0.5 / rate.perSecond }.map(\.frame).sorted()
        worstDelayMs = max(delays.map(\.delay).max() ?? 0, 0) * 1000
    }
}

/// Where a frame that was dropped or late fell: in the first second of playing, in the half
/// second after a cut, or elsewhere.
public enum PlaybackPlace: Sendable {
    case start, cut, elsewhere

    public init(of frame: Int, from: Int, cuts: [Int], rate: FrameRate) {
        if frame < from + Int(rate.perSecond) { self = .start }
        else if cuts.contains(where: { frame >= $0 && frame < $0 + Int(rate.perSecond) / 2 }) { self = .cut }
        else { self = .elsewhere }
    }
}

/// The longest a picture may stay on the screen while the film plays, in seconds.
public let longestPlaybackHold = 0.5

/// What is wrong with a stretch of playing, one sentence each; empty when it played well:
/// a picture dropped away from a start or a cut, or one that stayed longer than
/// `longestPlaybackHold`, as the screen shows it or because the next ones never came.
public func playbackFaults(
    dropped: [Int], from: Int, cuts: [Int], rate: FrameRate, longestHoldMs: Double = 0
) -> [String] {
    var faults: [String] = []
    let away = dropped.filter { PlaybackPlace(of: $0, from: from, cuts: cuts, rate: rate) == .elsewhere }
    if !away.isEmpty { faults.append("\(away.count) pictures dropped away from a start or a cut") }
    var run = 0, longest = 0, last = Int.min
    for frame in dropped.sorted() {
        run = frame - 1 == last ? run + 1 : 1
        (longest, last) = (max(longest, run), frame)
    }
    // The picture before the missing ones stays for theirs too.
    if longest > 0, Double(longest + 1) / rate.perSecond > longestPlaybackHold {
        faults.append("\(longest) pictures in a row never came")
    }
    if longestHoldMs > longestPlaybackHold * 1000 {
        faults.append("a picture stayed on the screen for \(Int(longestHoldMs)) ms")
    }
    return faults
}

/// Watches the pictures of a playing item: asks every 2 ms, beside the main thread, whether
/// there is a new one. The longest gap between two asks shows whether the watching itself
/// stalled, in which case a missing frame may be its fault.
public final class FrameMeter: @unchecked Sendable {
    private let output: AVPlayerItemVideoOutput
    private let rate: FrameRate
    private let lock = NSLock()
    private var arrivals: [FrameArrival] = []
    private var longestGap = 0.0
    private var task: Task<Void, Never>?

    public init(item: AVPlayerItem, rate: FrameRate) {
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        self.rate = rate
        item.add(output)
    }

    /// Takes the watcher off the item again.
    public func detach(from item: AVPlayerItem) { item.remove(output) }

    public func start() {
        task = Task.detached(priority: .userInitiated) { [self] in
            var before = CACurrentMediaTime()
            while !Task.isCancelled {
                let now = CACurrentMediaTime()
                ask(at: now, gap: now - before)
                before = now
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    private func ask(at host: CFTimeInterval, gap: Double) {
        let time = output.itemTime(forHostTime: host)
        var shown = CMTime.invalid
        let new = output.hasNewPixelBuffer(forItemTime: time)
            && output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) != nil
        lock.withLock {
            longestGap = max(longestGap, gap)
            if new, shown.isNumeric { arrivals.append(FrameArrival(frame: rate.frame(at: shown), time: time.seconds)) }
        }
    }

    /// The arrivals so far, to look at while playing.
    public var seen: [FrameArrival] { lock.withLock { arrivals } }

    public func stop() async -> (arrivals: [FrameArrival], longestPollGapMs: Double) {
        task?.cancel()
        await task?.value
        return lock.withLock { (arrivals, longestGap * 1000) }
    }
}
