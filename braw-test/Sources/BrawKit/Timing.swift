import Foundation

/// Frames `start ..< end` of a source clip.
public struct FrameRange: Equatable, Sendable {
    public let start: Int
    public let end: Int
    public var count: Int { end - start }

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }

    /// "12:60" means frames 12 to 59.
    public init(_ text: String) throws {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 2, parts[0] >= 0, parts[1] > parts[0] else {
            throw Failure("frame range must be START:END with END > START, got \(text)")
        }
        self.init(start: parts[0], end: parts[1])
    }

    public func checked(clipFrames: Int) throws -> FrameRange {
        guard start >= 0, count > 0, end <= clipFrames else {
            throw Failure("frame range \(start):\(end) is outside the clip's \(clipFrames) frames")
        }
        return self
    }
}

/// Which part of the WAV goes where on the cut's timeline, in seconds.
public struct AudioPlacement: Equatable, Sendable {
    public let sourceStart: Double
    public let timelineStart: Double
    public let duration: Double

    /// offset = t_audio - t_video, t_video being time on the exported cut.
    /// Positive: the event is later in the WAV, so the WAV's beginning is skipped.
    public init?(offset: Double, timelineDuration: Double, wavDuration: Double) {
        sourceStart = max(offset, 0)
        timelineStart = max(-offset, 0)
        duration = min(wavDuration - sourceStart, timelineDuration - timelineStart)
        if duration <= 0 { return nil }
    }
}
