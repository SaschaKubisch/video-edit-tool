import AVFoundation

// The sound of each clip as the film holds it: what matching found, what was set by hand,
// and what the composition takes from it.

/// The longest offset that can be typed, in seconds either way, as in the Python tool: a
/// larger number is a mistake, such as milliseconds typed as seconds.
public let typedOffsetLimit = 30.0

/// What was set by hand for a clip. It stays when matching runs again.
public struct HandSound: Equatable, Sendable {
    public let recording: URL
    /// The offset measured for this recording.
    public let measured: MeasuredOffset
    /// The typed offset, which wins over the measured one.
    public let typed: Double?
}

public struct ClipSound: Equatable, Sendable {
    /// What matching found, nil when the clip has no recording.
    public fileprivate(set) var match: SoundMatch?
    public fileprivate(set) var hand: HandSound?

    public var recording: URL? { hand?.recording ?? match?.recording }
    public var measured: MeasuredOffset? { hand?.measured ?? match?.measured }
    /// The offset in use: nil when there is no recording or no measurement and nothing typed.
    public var offset: Double? { hand?.typed ?? measured?.seconds }
}

/// The recording a clip plays with, and at which offset.
public struct UsedSound: Equatable, Sendable {
    public let recording: URL
    /// Audio time minus video time, in seconds.
    public let offset: Double
}

/// An operation on the sound of clips. There is no other way to change it (invariant I3).
public enum SoundEdit: Sendable {
    /// The result of a matching run. Clips that are not named are left as they are; a nil
    /// value says that the clip has no recording. What was set by hand stays.
    case matched([URL: SoundMatch?])
    /// Another recording, chosen by hand, with the offset measured for it. A typed offset
    /// belonged to the recording before and is dropped.
    case choose(clip: URL, recording: URL, measured: MeasuredOffset)
    /// A typed offset for the recording the clip has now.
    case type(clip: URL, offset: Double)
    /// Drops what was set by hand.
    case backToMatch(clip: URL)
}

/// The sound of every clip that was looked at, by the clip's file.
public struct SoundBook: Equatable, Sendable {
    public private(set) var clips: [URL: ClipSound] = [:]

    public init() {}

    public subscript(clip: URL) -> ClipSound? { clips[clip] }

    /// Nil: the clip keeps its camera sound.
    public func used(for clip: URL) -> UsedSound? {
        guard let sound = clips[clip], let recording = sound.recording, let offset = sound.offset else { return nil }
        return UsedSound(recording: recording, offset: offset)
    }

    /// The recordings the film takes sound from.
    public var recordings: [URL] { clips.keys.compactMap { used(for: $0)?.recording } }

    public mutating func apply(_ edit: SoundEdit) throws {
        switch edit {
        case .matched(let found):
            for (clip, match) in found { clips[clip, default: ClipSound()].match = match }
        case .choose(let clip, let recording, let measured):
            clips[clip, default: ClipSound()].hand = HandSound(recording: recording, measured: measured, typed: nil)
        case .type(let clip, let offset):
            guard offset.isFinite, abs(offset) <= typedOffsetLimit else {
                throw Failure("An offset is between -\(Int(typedOffsetLimit)) and \(Int(typedOffsetLimit)) seconds.")
            }
            guard let sound = clips[clip], let recording = sound.recording, let measured = sound.measured else {
                throw Failure("Choose a recording before typing an offset.")
            }
            clips[clip]?.hand = HandSound(recording: recording, measured: measured, typed: offset)
        case .backToMatch(let clip):
            clips[clip]?.hand = nil
        }
    }
}

/// The part of a recording that sounds during a piece of the film.
struct RecordingPiece {
    /// Holds the asset of `track`, which the track alone does not keep alive.
    let asset: AVURLAsset
    let track: AVAssetTrack
    let range: CMTimeRange
    /// From the start of the piece to the start of `range`.
    let delay: CMTime
}

/// `source` is the stretch of the clip that the piece shows, from the clip's first frame.
/// Video time t sounds as recording time t + offset. Where the recording starts later or
/// ends earlier than the piece there is silence, as in the Python tool; nil when it does
/// not reach the piece at all.
func recordingPiece(_ used: UsedSound, for source: CMTimeRange, of clip: Clip) async throws -> RecordingPiece? {
    let asset = AVURLAsset(url: used.recording, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
        throw Failure("\(used.recording.lastPathComponent) cannot be read. It holds the sound of \(clip.name).")
    }
    let whole = try await track.load(.timeRange)
    let wanted = CMTimeRange(start: whole.start + source.start + CMTime(seconds: used.offset, preferredTimescale: 96000),
                             duration: source.duration)
    let range = CMTimeRangeGetIntersection(wanted, otherRange: whole)
    guard range.duration.seconds > 0 else { return nil }
    return RecordingPiece(asset: asset, track: track, range: range, delay: range.start - wanted.start)
}
