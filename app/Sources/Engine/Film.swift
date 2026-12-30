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

/// A stretch of one clip on the film: `count` frames from frame `start` of the clip.
public struct Segment: Equatable, Sendable {
    public let clip: Clip
    public let start: Int
    public let count: Int
}

/// An operation that changes the film. There is no other way to change one (invariant I3).
public enum FilmEdit: Sendable {
    case append(Clip, start: Int, count: Int)
    case setSize(FrameSize)
    case sound(SoundEdit)
    /// The sound known before the film's first clip.
    case sounds(SoundBook)
    /// The same clip in another place: every segment of the file at `missing` uses `file`.
    case relink(missing: URL, file: Clip)
}

/// The document: the clips it uses, the segments in order, and the film's size and rate.
public struct Film: Equatable, Sendable {
    public private(set) var size: FrameSize
    public let rate: FrameRate
    public private(set) var segments: [Segment] = []
    /// The recording and offset of each clip.
    public private(set) var sounds = SoundBook()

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
            guard clip.rate == rate else { throw Failure("\(clip.name) has another frame rate than the film.") }
            guard start >= 0, count > 0, start + count <= clip.frameCount else {
                throw Failure("Frames \(start) to \(start + count) are outside \(clip.name), which has \(clip.frameCount).")
            }
            segments.append(Segment(clip: clip, start: start, count: count))
        case .setSize(let new):
            guard new.width > 0, new.height > 0 else { throw Failure("A film needs a width and a height.") }
            size = new
        case .sound(let edit):
            try sounds.apply(edit)
        case .sounds(let book):
            sounds = book
        case .relink(let missing, let file):
            segments = try relinked(segments, missing, to: file)
            sounds.moveClip(missing, to: file.url)
        }
    }

    /// The film that shows one whole clip in its own size and rate, for the viewer.
    public static func preview(of clip: Clip, sounds: SoundBook = SoundBook()) throws -> Film {
        var film = Film(rate: clip.rate, size: FrameSize(width: clip.width, height: clip.height))
        try film.apply(.append(clip, start: 0, count: clip.frameCount))
        try film.apply(.sounds(sounds))
        return film
    }
}
