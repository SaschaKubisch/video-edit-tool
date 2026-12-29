import CoreMedia

/// Frames per second as a fraction, so that times are whole frames: 30000/1001 is 29.97.
public struct FrameRate: Equatable, Sendable {
    public let frames: Int
    public let seconds: Int

    public init(_ frames: Int, _ seconds: Int) {
        self.frames = frames
        self.seconds = seconds
    }

    /// From a track's shortest frame duration; `nominal` is used when the track names none.
    public init?(minimumFrameDuration duration: CMTime, nominal: Float) {
        if duration.isValid, duration.value > 0 {
            self.init(Int(duration.timescale), Int(duration.value))
        } else if nominal > 0 {
            let milli = Int((Double(nominal) * 1000).rounded())
            if milli % 1000 == 0 { self.init(milli / 1000, 1) } else { self.init(milli, 1000) }
        } else {
            return nil
        }
    }

    public var perSecond: Double { Double(frames) / Double(seconds) }

    public static func == (a: FrameRate, b: FrameRate) -> Bool { a.frames * b.seconds == b.frames * a.seconds }

    public func time(ofFrame frame: Int) -> CMTime {
        CMTime(value: CMTimeValue(frame * seconds), timescale: CMTimeScale(frames))
    }

    /// The frame that is on screen at `time`.
    public func frame(at time: CMTime) -> Int {
        guard time.isNumeric else { return 0 }
        return Int((time.seconds * perSecond + 0.001).rounded(.down))
    }

    /// Minutes, seconds, frames.
    public func timecode(ofFrame frame: Int) -> String {
        let whole = max(1, Int(perSecond.rounded()))
        let second = frame / whole
        return String(format: "%02d:%02d:%02d", second / 60, second % 60, frame % whole)
    }
}
