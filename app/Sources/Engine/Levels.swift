import Foundation

/// How loud the film is and how its sound changes at the cuts and at both ends. The starting
/// values are those of the Python tool.
public struct SoundLevels: Equatable, Sendable {
    /// Bring each scene and then the film to `target`.
    public var levelled = true
    /// Integrated loudness in LUFS.
    public var target = -14.0
    /// The highest true peak in dBTP.
    public var peak = -1.0
    /// The most a scene is turned up, in dB.
    public var maxGain = 12.0
    /// Seconds.
    public var fadeIn = 1.0
    public var fadeOut = 2.0
    /// Seconds, at every cut that has none of its own.
    public var crossfade = 0.5

    public init() {}

    /// The sound as recorded, cut hard: a clip on its own in the viewer.
    public static var off: SoundLevels {
        var levels = SoundLevels()
        (levels.levelled, levels.fadeIn, levels.fadeOut, levels.crossfade) = (false, 0, 0, 0)
        return levels
    }

    public static let targets = -40.0...(-5.0), peaks = -12.0...0.0, gains = 0.0...30.0
    public static let fades = 0.0...30.0, crossfades = 0.0...5.0

    func check() throws {
        func within(_ value: Double, _ range: ClosedRange<Double>, _ name: String, _ unit: String) throws {
            // Written so that a value that is no number fails too.
            guard range.contains(value) else {
                throw Failure("\(name) is between \(range.lowerBound.formatted()) and \(range.upperBound.formatted()) \(unit).")
            }
        }
        try within(target, Self.targets, "The loudness", "LUFS")
        try within(peak, Self.peaks, "The peak limit", "dBTP")
        try within(maxGain, Self.gains, "The largest gain", "dB")
        try within(fadeIn, Self.fades, "The fade in", "seconds")
        try within(fadeOut, Self.fades, "The fade out", "seconds")
        try within(crossfade, Self.crossfades, "A crossfade", "seconds")
    }
}
