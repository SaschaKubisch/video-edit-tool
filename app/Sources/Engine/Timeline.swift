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
    /// frame rate: the first clip on the timeline sets the rate. A clip of another rate
    /// keeps its speed; of it, what fills whole film frames is taken.
    public static func adding(_ clip: Clip, to film: Film?) throws -> Film {
        var film = film ?? Film(rate: clip.rate)
        if film.segments.isEmpty { try film.apply(.setRate(clip.rate)) }
        try film.apply(.append(clip, start: 0, count: clip.frames(at: film.rate)))
        return film
    }
}

/// An end of a segment, as it is dragged.
public enum ClipEdge: Sendable {
    case start, end
}

/// `frame`, or the target nearest to it when one is within `reach` frames.
public func snapped(_ frame: Int, to targets: [Int], within reach: Int) -> Int {
    let near = targets.min { abs($0 - frame) < abs($1 - frame) }
    return near.map { abs($0 - frame) <= reach ? $0 : frame } ?? frame
}

extension Film {
    public func placement(_ id: SegmentID) -> Placement? { placements.first { $0.segment.id == id } }

    /// The segment that is on screen at a film frame.
    public func placement(at frame: Int) -> Placement? {
        placements.first { frame >= $0.start && frame < $0.start + $0.segment.count }
    }

    /// What a dragged edge of segment `id` snaps to: the playhead, the start of the film and
    /// the edges of the other segments.
    public func snapTargets(dragging id: SegmentID, playhead: Int) -> [Int] {
        [playhead, 0] + placements.filter { $0.segment.id != id }.flatMap { [$0.start, $0.start + $0.segment.count] }
    }

    /// What `.trim` gets after one edge of a segment was dragged by `delta` frames. The edge
    /// snaps to `targets` and stops where the material ends or one frame is left.
    public func trimmed(_ id: SegmentID, _ edge: ClipEdge, by delta: Int, snapTo targets: [Int] = [],
                        within reach: Int = 0) -> (start: Int, count: Int)? {
        guard let placed = placement(id) else { return nil }
        let segment = placed.segment
        let from = edge == .start ? placed.start : placed.start + segment.count
        let moved = (targets.isEmpty ? from + delta : snapped(from + delta, to: targets, within: reach)) - from
        switch edge {
        case .start:
            let start = min(max(segment.start + moved, 0), segment.start + segment.count - 1)
            return (start, segment.start + segment.count - start)
        case .end:
            return (segment.start, min(max(segment.count + moved, 1), segment.clip.frames(at: rate) - segment.start))
        }
    }

    /// What `.move` gets when segment `id` is dropped at a film frame: it goes before the
    /// first other segment whose middle lies after that frame, or to the end.
    public func dropTarget(dragging id: SegmentID, at frame: Int) -> SegmentID? {
        placements.first { $0.segment.id != id && frame * 2 < $0.start * 2 + $0.segment.count }?.segment.id
    }

    /// The frame of this film that shows what frame `frame` of `old` showed. Where that
    /// picture is gone: the nearest of its segment, else the start of what followed it.
    public func frame(following old: Film, at frame: Int) -> Int {
        let last = max(frameCount - 1, 0)
        guard let was = old.placement(at: frame) else { return min(max(frame, 0), last) }
        var source = was.segment.start + (frame - was.start)
        // An emptied film may have been filled again at another rate.
        if old.rate != rate { source = rate.frame(at: old.rate.time(ofFrame: source)) }
        let showing = placements.filter {
            $0.segment.clip.url == was.segment.clip.url
                && source >= $0.segment.start && source < $0.segment.start + $0.segment.count
        }
        if let here = showing.first(where: { $0.segment.id == was.segment.id }) ?? showing.first {
            return here.start + source - here.segment.start
        }
        if let same = placement(was.segment.id) {
            return same.start + min(max(source - same.segment.start, 0), same.segment.count - 1)
        }
        let followed = old.segments.drop { $0.id != was.segment.id }.dropFirst()
        return followed.lazy.compactMap { placement($0.id)?.start }.first ?? last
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
