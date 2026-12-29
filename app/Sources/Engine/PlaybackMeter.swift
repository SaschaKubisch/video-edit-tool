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
