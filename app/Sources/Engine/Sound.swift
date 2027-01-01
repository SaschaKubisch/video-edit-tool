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

    init(match: SoundMatch? = nil, hand: HandSound? = nil) {
        self.match = match
        self.hand = hand
    }

    /// The match is uncertain and nothing was set by hand: the film plays the camera sound
    /// until the user confirms the recording.
    public var isUnconfirmed: Bool { hand == nil && match?.isUncertain == true && match?.measured.seconds != nil }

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
    /// The user takes the uncertain match: a hand setting like the others.
    case confirm(clip: URL)
    /// Drops what was set by hand.
    case backToMatch(clip: URL)
    /// A recording that moved: every clip that used the file at `missing` uses `file`, which
    /// must have the recording's name and size.
    case relink(missing: URL, file: URL)
}

/// The sound of every clip that was looked at, by the clip's file.
public struct SoundBook: Equatable, Sendable {
    public private(set) var clips: [URL: ClipSound] = [:]
    /// The size in bytes of each recording a clip refers to, to know the file again.
    public private(set) var bytes: [URL: Int64] = [:]

    public init() {}

    /// A book as a film's file holds it.
    init(clips: [URL: ClipSound], bytes: [URL: Int64]) {
        self.clips = clips
        self.bytes = bytes
    }

    public subscript(clip: URL) -> ClipSound? { clips[clip] }

    /// Nil: the clip keeps its camera sound.
    public func used(for clip: URL) -> UsedSound? {
        guard let sound = clips[clip], !sound.isUnconfirmed,
              let recording = sound.recording, let offset = sound.offset else { return nil }
        return UsedSound(recording: recording, offset: offset)
    }

    /// The recordings the film takes sound from.
    public var recordings: [URL] { clips.keys.compactMap { used(for: $0)?.recording } }

    /// Every recording that is named, whether the film takes sound from it or not.
    public var referenced: [URL] {
        clips.values.flatMap { [$0.match?.recording, $0.hand?.recording] }.compactMap { $0 }
    }

    public var hasHandSettings: Bool { clips.values.contains { $0.hand != nil } }

    public mutating func apply(_ edit: SoundEdit) throws {
        try change(edit)
        // Each size is that of the file when it was last chosen or matched.
        switch edit {
        case .matched(let found): found.values.forEach { $0.map { note($0.recording) } }
        case .choose(_, let recording, _): note(recording)
        case .relink(_, let file): note(file)
        case .type, .confirm, .backToMatch: break
        }
        let kept = Set(referenced)
        bytes = bytes.filter { kept.contains($0.key) }
    }

    private mutating func note(_ recording: URL) {
        if let size = fileBytes(recording) { bytes[recording] = size }
    }

    /// The sound of a clip goes with it to its new place.
    public mutating func moveClip(_ old: URL, to new: URL) {
        guard old != new, let sound = clips.removeValue(forKey: old) else { return }
        clips[new] = sound
    }

    /// For undo and redo: what was set by hand as in this book, what matching found as in
    /// `now`. A matching run that finished after a step is not undone with it.
    public func keepingFacts(of now: SoundBook) -> SoundBook {
        var result = SoundBook()
        for clip in Set(clips.keys).union(now.clips.keys) {
            let sound = ClipSound(match: now.clips[clip]?.match, hand: clips[clip]?.hand)
            // An entry without either says "no recording": only matching writes that.
            if sound.match == nil, sound.hand == nil, clips[clip] == nil, now.clips[clip]?.hand != nil { continue }
            result.clips[clip] = sound
        }
        let kept = Set(result.referenced)
        result.bytes = bytes.merging(now.bytes) { $1 }.filter { kept.contains($0.key) }
        return result
    }

    /// A recording that was found elsewhere, without looking at the disk again.
    public mutating func moveRecording(_ missing: URL, to file: URL) {
        func moved(_ url: URL) -> URL { url == missing ? file : url }
        for (clip, sound) in clips {
            if let match = sound.match {
                clips[clip]?.match = SoundMatch(recording: moved(match.recording), measured: match.measured,
                                                certainty: match.certainty)
            }
            if let hand = sound.hand {
                clips[clip]?.hand = HandSound(recording: moved(hand.recording), measured: hand.measured,
                                              typed: hand.typed)
            }
        }
        if let size = bytes.removeValue(forKey: missing) { bytes[file] = size }
    }

    private mutating func relinkRecording(_ missing: URL, to file: URL) throws {
        guard referenced.contains(missing) else {
            throw Failure("No clip has the recording \(missing.lastPathComponent).")
        }
        if let reason = misfit(file, name: missing.lastPathComponent, bytes: bytes[missing]) {
            throw Failure("\(file.lastPathComponent) \(reason).")
        }
        moveRecording(missing, to: file)
    }

    private mutating func change(_ edit: SoundEdit) throws {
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
        case .confirm(let clip):
            guard let sound = clips[clip], sound.isUnconfirmed, let match = sound.match else {
                throw Failure("There is no uncertain match to confirm.")
            }
            clips[clip]?.hand = HandSound(recording: match.recording, measured: match.measured, typed: nil)
        case .backToMatch(let clip):
            clips[clip]?.hand = nil
        case .relink(let missing, let file):
            try relinkRecording(missing, to: file)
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
func recordingPiece(_ used: UsedSound, for source: CMTimeRange, of clip: Clip,
                    bytes: Int64? = nil) async throws -> RecordingPiece? {
    // Another file at the recording's place must not be heard in its stead.
    if let bytes, let size = fileBytes(used.recording), size != bytes {
        throw Failure("\(used.recording.lastPathComponent) is not the recording of \(clip.name): another file size.")
    }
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

private func fileBytes(_ url: URL) -> Int64? {
    // A fresh URL: a URL remembers what it once read about its file.
    let fresh = URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
    return (try? fresh.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
}

/// Why `file` is not the recording with that name and size, or nil when it is. Names are
/// compared without regard to upper and lower case, as macOS does.
private func misfit(_ file: URL, name: String, bytes: Int64?) -> String? {
    if file.lastPathComponent.compare(name, options: .caseInsensitive) != .orderedSame { return "has another name" }
    guard let size = fileBytes(file) else { return "cannot be read" }
    if let bytes, size != bytes {
        return "has another file size: \(size) bytes, the film's recording has \(bytes)"
    }
    return nil
}

/// A recording the film plays from whose file is not where the film expects it, and why.
public struct MissingRecording: Equatable, Identifiable, Sendable {
    public let url: URL
    public let bytes: Int64?
    public let reason: String

    public var id: URL { url }
    public var name: String { url.lastPathComponent }
}

/// The recordings of the film's clips whose files are gone or are not the recorded ones.
public func missingRecordings(of film: Film) -> [MissingRecording] {
    var seen: Set<URL> = []
    return film.clips.compactMap { clip in
        guard let used = film.sounds.used(for: clip.url), seen.insert(used.recording).inserted else { return nil }
        let url = used.recording, bytes = film.sounds.bytes[url]
        let folder = url.deletingLastPathComponent().path
        if fileBytes(url) == nil {
            return MissingRecording(url: url, bytes: bytes, reason: "Not found in \(folder).")
        }
        return misfit(url, name: url.lastPathComponent, bytes: bytes).map {
            MissingRecording(url: url, bytes: bytes, reason: "The file in \(folder) \($0).")
        }
    }
}

/// What a search of a folder gave for missing recordings.
public struct RecordingSearch: Sendable {
    public struct Found: Sendable {
        public let missing: URL
        public let file: URL
    }

    public var found: [Found] = []
    public var refused: [MissingRecording] = []
}

/// Looks for the recordings by name directly in `folder`, which may be a link. Only reads.
public func findRecordings(_ missing: [MissingRecording], in folder: URL) throws -> RecordingSearch {
    let files = try recordingFiles(in: folder.resolvingSymlinksInPath())
    var search = RecordingSearch()
    for recording in missing {
        let named = files.filter { $0.lastPathComponent.compare(recording.name, options: .caseInsensitive) == .orderedSame }
        guard let file = named.first(where: { $0.lastPathComponent == recording.name }) ?? named.first else { continue }
        if let reason = misfit(file, name: recording.name, bytes: recording.bytes) {
            search.refused.append(MissingRecording(url: recording.url, bytes: recording.bytes,
                reason: "\(file.lastPathComponent) in \(folder.lastPathComponent) \(reason)."))
        } else {
            search.found.append(RecordingSearch.Found(missing: recording.url, file: file))
        }
    }
    return search
}
