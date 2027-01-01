import Foundation

public struct FrameSize: Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// The size of a new film.
    public static let new = FrameSize(width: 3840, height: 2160)
}

/// Names a segment for as long as the film holds it: two segments may show the same clip.
public typealias SegmentID = Int

/// A stretch of one clip on the film. `start` and `count` are frames at the film's rate,
/// also when the clip has another: the stretch begins `start` film frames of time into the
/// clip and lasts `count` of them. So every position on the film is a whole number, and a
/// part cut off a clip shows the same source pictures as before the cut.
public struct Segment: Equatable, Sendable {
    public let id: SegmentID
    public internal(set) var clip: Clip
    public internal(set) var start: Int
    public internal(set) var count: Int
    /// How the picture goes into the film's frame (Framing.swift).
    public internal(set) var framing = Framing.asIs
    /// The crossfade of the sound at the cut before this segment, in seconds; nil for the
    /// film's.
    public internal(set) var crossfade: Double?
}

/// An operation that changes the film. There is no other way to change one (invariant I3).
public enum FilmEdit: Sendable {
    case append(Clip, start: Int, count: Int)
    /// The frame rate of a film that has no segments; with segments it is theirs.
    case setRate(FrameRate)
    /// The stretch of its clip that the segment shows. The film has no gaps, so what
    /// follows moves up or back.
    case trim(SegmentID, start: Int, count: Int)
    /// Cuts the segment before film frame `at`. The first part keeps the id, the second
    /// gets a new one.
    case split(SegmentID, at: Int)
    /// Puts the segment before another one, or at the end for nil.
    case move(SegmentID, before: SegmentID?)
    case delete(SegmentID)
    case framing(SegmentID, Framing)
    case setSize(FrameSize)
    /// The film's loudness, fades and crossfade.
    case levels(SoundLevels)
    /// The crossfade at the cut before this segment; nil takes the film's again.
    case crossfade(SegmentID, Double?)
    case sound(SoundEdit)
    /// The sound known before the film's first clip.
    case sounds(SoundBook)
    case colour(ColourEdit)
    /// What was chosen about colour before the film's first clip.
    case colours(FilmColour)
    /// The same clip in another place: every segment of the file at `missing` uses `file`.
    case relink(missing: URL, file: Clip)
    /// Undo and redo: the film as it was, except for the facts that are not the user's
    /// doing. What matching found and where moved files are stay as they are now.
    case restore(Film, moved: [FileMove])
}

/// A file that was found in another place. Earlier states of the film follow it.
public enum FileMove: Equatable, Sendable {
    case clip(missing: URL, file: Clip)
    case recording(missing: URL, file: URL)
}

/// The document: the clips it uses, the segments in order, and the film's size and rate.
public struct Film: Equatable, Sendable {
    public private(set) var size: FrameSize
    public private(set) var rate: FrameRate
    public private(set) var segments: [Segment] = []
    /// The id of the next new segment. An id is not given out again after a delete.
    private(set) var nextSegment: SegmentID = 1
    /// The recording and offset of each clip.
    public private(set) var sounds = SoundBook()
    /// The looks and the user's word on each clip.
    public private(set) var colour = FilmColour()
    /// Loudness, fades and crossfade.
    public private(set) var levels = SoundLevels()

    public init(rate: FrameRate, size: FrameSize = .new) {
        self.rate = rate
        self.size = size
    }

    public var clips: [Clip] {
        segments.reduce(into: []) { found, segment in
            if !found.contains(segment.clip) { found.append(segment.clip) }
        }
    }

    public var frameCount: Int { segments.reduce(0) { $0 + $1.count } }

    public mutating func apply(_ edit: FilmEdit) throws {
        switch edit {
        case .append(let clip, let start, let count):
            try check(start: start, count: count, of: clip)
            segments.append(Segment(id: takeID(), clip: clip, start: start, count: count))
        case .setRate(let new):
            guard segments.isEmpty else { throw Failure("The film's clips set its frame rate.") }
            rate = new
        case .trim(let id, let start, let count):
            let index = try index(of: id)
            let old = segments[index]
            try check(start: start, count: count, of: old.clip)
            segments[index].start = start
            segments[index].count = count
        case .split(let id, let at):
            let index = try index(of: id)
            let old = segments[index], placed = placements[index].start
            guard at > placed, at < placed + old.count else {
                throw Failure("\(old.clip.name) cannot be split there: a split leaves at least one frame on each side.")
            }
            let first = at - placed
            segments[index].count = first
            segments.insert(Segment(id: takeID(), clip: old.clip, start: old.start + first, count: old.count - first,
                                    framing: old.framing), at: index + 1)
        case .move(let id, let before):
            let from = try index(of: id)
            if let before { _ = try index(of: before) }
            guard before != id else { return }
            let segment = segments.remove(at: from)
            segments.insert(segment, at: before.flatMap { other in segments.firstIndex { $0.id == other } } ?? segments.count)
        case .delete(let id):
            segments.remove(at: try index(of: id))
        case .framing(let id, let framing):
            segments[try index(of: id)].framing = framing
        case .levels(let new):
            try new.check()
            levels = new
        case .crossfade(let id, let seconds):
            let index = try index(of: id)
            if let seconds, !SoundLevels.crossfades.contains(seconds) {
                var levels = SoundLevels()
                levels.crossfade = seconds
                try levels.check()
            }
            segments[index].crossfade = seconds
        case .setSize(let new):
            guard new.width > 0, new.height > 0 else { throw Failure("A film needs a width and a height.") }
            size = new
        case .sound(let edit):
            try sounds.apply(edit)
        case .sounds(let book):
            sounds = book
        case .colour(let edit):
            try colour.apply(edit)
        case .colours(let chosen):
            colour = chosen
        case .relink(let missing, let file):
            segments = try relinked(segments, missing, to: file)
            sounds.moveClip(missing, to: file.url)
            colour.moveClip(missing, to: file.url)
        case .restore(var earlier, let moved):
            for move in moved { earlier.follow(move) }
            let now = sounds
            (size, rate, segments, nextSegment) = (earlier.size, earlier.rate, earlier.segments, earlier.nextSegment)
            sounds = earlier.sounds.keepingFacts(of: now)
            colour = earlier.colour
            levels = earlier.levels
        }
    }

    public func segment(_ id: SegmentID) -> Segment? { segments.first { $0.id == id } }

    /// The segment goes on in its file exactly where the one before it stops, as the second
    /// part of a split does: the two sound as one, with no cut to fade.
    public func continues(_ id: SegmentID) -> Bool {
        guard let index = segments.firstIndex(where: { $0.id == id }), index > 0 else { return false }
        let before = segments[index - 1], segment = segments[index]
        return before.clip.url == segment.clip.url && before.start + before.count == segment.start
    }

    private func index(of id: SegmentID) throws -> Int {
        guard let index = segments.firstIndex(where: { $0.id == id }) else {
            throw Failure("The film has no clip number \(id) on its timeline.")
        }
        return index
    }

    private func check(start: Int, count: Int, of clip: Clip) throws {
        guard count > 0 else { throw Failure("A clip on the timeline has at least one frame.") }
        // Written so that no sum of two large numbers is needed.
        let material = clip.frames(at: rate)
        guard material > 0 else { throw Failure("\(clip.name) is shorter than one frame of the film.") }
        guard start >= 0, start < material, count <= material - start else {
            throw Failure("\(count) frames from frame \(start) are outside \(clip.name), which has \(material).")
        }
    }

    private mutating func takeID() -> SegmentID {
        defer { nextSegment += 1 }
        return nextSegment
    }

    /// For the film's file: the ids it was saved with, one per segment.
    mutating func number(_ ids: [SegmentID], next: SegmentID?) throws {
        let next = next ?? (ids.max() ?? 0) + 1
        guard ids.count == segments.count, Set(ids).count == ids.count, ids.allSatisfy({ $0 > 0 && $0 < next }), next > 0
        else { throw Failure("The film file is damaged and cannot be read.") }
        segments = zip(ids, segments).map {
            Segment(id: $0, clip: $1.clip, start: $1.start, count: $1.count, framing: $1.framing,
                    crossfade: $1.crossfade)
        }
        nextSegment = next
    }

    private mutating func follow(_ move: FileMove) {
        switch move {
        case .clip(let missing, let file):
            for index in segments.indices where segments[index].clip.url == missing { segments[index].clip = file }
            sounds.moveClip(missing, to: file.url)
            colour.moveClip(missing, to: file.url)
        case .recording(let missing, let file):
            sounds.moveRecording(missing, to: file)
        }
    }

    /// The film that shows one whole clip in its own size and rate, for the viewer.
    public static func preview(of clip: Clip, sounds: SoundBook = SoundBook(),
                               colour: FilmColour = FilmColour()) throws -> Film {
        var film = Film(rate: clip.rate, size: FrameSize(width: clip.width, height: clip.height))
        // A clip on its own is heard as it was recorded.
        try film.apply(.levels(.off))
        try film.apply(.append(clip, start: 0, count: clip.frameCount))
        try film.apply(.sounds(sounds))
        try film.apply(.colours(colour))
        return film
    }
}
