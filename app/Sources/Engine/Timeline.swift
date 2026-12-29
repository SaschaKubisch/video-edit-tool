import Foundation

/// A segment with the film frame it starts on.
public struct Placement: Equatable, Sendable {
    public let segment: Segment
    public let start: Int
}

extension Film {
    /// The segments one after the other, as the timeline shows them and the composition plays them.
    public var placements: [Placement] {
        var start = 0
        return segments.map { segment in
            defer { start += segment.count }
            return Placement(segment: segment, start: start)
        }
    }

    /// The film with the whole clip at its end. Without a film, a new one in the clip's
    /// frame rate: the first clip on the timeline sets the rate.
    public static func adding(_ clip: Clip, to film: Film?) throws -> Film {
        var film = film ?? Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: clip.frameCount))
        return film
    }
}

/// Where the frames of a film lie on a ruler `width` wide that shows the whole film.
public struct TimelineScale: Sendable {
    public struct Tick: Equatable, Sendable {
        public let frame: Int
        public let label: String
    }

    public let frameCount: Int
    public let width: Double

    public init(frameCount: Int, width: Double) {
        self.frameCount = frameCount
        self.width = width
    }

    public func x(ofFrame frame: Int) -> Double {
        frameCount > 0 ? Double(frame) / Double(frameCount) * width : 0
    }

    /// The frame under `x`, never outside the film.
    public func frame(atX x: Double) -> Int {
        guard width > 0, frameCount > 0 else { return 0 }
        return min(max(Int((x / width * Double(frameCount)).rounded(.down)), 0), frameCount - 1)
    }

    /// Times to label, in minutes and seconds, at least `spacing` apart.
    public func ticks(rate: FrameRate, spacing: Double = 70) -> [Tick] {
        guard frameCount > 0, width > 0 else { return [] }
        let seconds = Double(frameCount) / rate.perSecond
        let steps: [Int] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let step = steps.first { Double($0) / seconds * width >= spacing } ?? 7200
        var ticks: [Tick] = []
        for second in stride(from: 0, through: Int(seconds + 0.001), by: step) {
            let frame = Int((Double(second) * rate.perSecond).rounded())
            ticks.append(Tick(frame: frame, label: String(format: "%d:%02d", second / 60, second % 60)))
        }
        return ticks
    }
}
