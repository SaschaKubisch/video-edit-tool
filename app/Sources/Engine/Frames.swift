import CoreMedia

/// Frames per second as a fraction, so that times are whole frames: 30000/1001 is 29.97.
public struct FrameRate: Equatable, Sendable {
    public let frames: Int
    public let seconds: Int

    public init(_ frames: Int, _ seconds: Int) {
        self.frames = frames
        self.seconds = seconds
    }

    /// From a track's shortest frame duration; `nominal` is used when the track names none,
    /// or one of less than a picture an hour.
    public init?(minimumFrameDuration duration: CMTime, nominal: Float) {
        // Slower than this, a duration's number times a rate may hold in no integer.
        let slowest = 1.0 / 3600
        let timed = duration.isValid && duration.value > 0
            && Double(duration.timescale) / Double(duration.value) >= slowest
        let named: Double
        if timed {
            named = Double(duration.timescale) / Double(duration.value)
        } else if Double(nominal) >= slowest {
            named = Double(nominal)
        } else {
            return nil
        }
        // No video is this fast, and a time's scale holds no such number.
        guard named <= 1_000_000 else { return nil }
        // 23.976, 29.97 and 59.94 are whole numbers times 1000/1001. A track may name them
        // rounded (the Blackmagic extension says 1000/29970), which would miss frames.
        let whole = named.rounded()
        if whole >= 1, abs(named - whole * 1000 / 1001) < 0.005 {
            self.init(Int(whole) * 1000, 1001)
        } else if timed {
            self.init(Int(duration.timescale), Int(duration.value))
        } else {
            self.init(max(1, Int((named * 1000).rounded())), 1000)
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
        return Int(min((time.seconds * perSecond + 0.001).rounded(.down), Double(Clip.most)))
    }

    /// The frame whose start is nearest to `time`, nil for a time that is none.
    func nearestFrame(to time: CMTime) -> Int? {
        time.isNumeric ? Int(min((time.seconds * perSecond).rounded(), Double(Clip.most))) : nil
    }

    /// Minutes, seconds, frames.
    public func timecode(ofFrame frame: Int) -> String {
        let whole = max(1, Int(perSecond.rounded()))
        let second = frame / whole
        return String(format: "%02d:%02d:%02d", second / 60, second % 60, frame % whole)
    }
}

extension Clip {
    /// The most frames a clip counts: more than a year of any video, and few enough that the
    /// time of every one of them fits. Only a damaged file comes near it.
    static let most = 1_000_000_000

    /// How many whole frames of a film at `film` the clip can fill: its material on such a
    /// film. The last one ends no later than the clip does. In whole numbers, so that a long
    /// clip does not drift.
    public func frames(at film: FrameRate) -> Int {
        // A frame count times two rates does not fit in 64 bits, as with an hour of a clip
        // whose rate is counted in nanoseconds. The product is kept in 128.
        let divisor = UInt(rate.frames * film.seconds)
        let product = UInt(max(frameCount, 0)).multipliedFullWidth(by: UInt(rate.seconds * film.frames))
        guard product.high < divisor else { return Clip.most }
        return Int(min(divisor.dividingFullWidth(product).quotient, UInt(Clip.most)))
    }
}
