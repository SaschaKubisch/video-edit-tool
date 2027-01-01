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
        let named: Double
        if duration.isValid, duration.value > 0 {
            named = Double(duration.timescale) / Double(duration.value)
        } else if nominal > 0 {
            named = Double(nominal)
        } else {
            return nil
        }
        // 23.976, 29.97 and 59.94 are whole numbers times 1000/1001. A track may name them
        // rounded (the Blackmagic extension says 1000/29970), which would miss frames.
        let whole = named.rounded()
        if abs(named - whole * 1000 / 1001) < 0.005 {
            self.init(Int(whole) * 1000, 1001)
        } else if duration.isValid, duration.value > 0 {
            self.init(Int(duration.timescale), Int(duration.value))
        } else {
            self.init(Int((named * 1000).rounded()), 1000)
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

    /// The frame whose start is nearest to `time`, nil for a time that is none.
    func nearestFrame(to time: CMTime) -> Int? {
        time.isNumeric ? Int((time.seconds * perSecond).rounded()) : nil
    }

    /// Minutes, seconds, frames.
    public func timecode(ofFrame frame: Int) -> String {
        let whole = max(1, Int(perSecond.rounded()))
        let second = frame / whole
        return String(format: "%02d:%02d:%02d", second / 60, second % 60, frame % whole)
    }
}

extension Clip {
    /// How many whole frames of a film at `film` the clip can fill: its material on such a
    /// film. The last one ends no later than the clip does. In whole numbers, so that a long
    /// clip does not drift.
    public func frames(at film: FrameRate) -> Int {
        frameCount * rate.seconds * film.frames / (rate.frames * film.seconds)
    }
}
