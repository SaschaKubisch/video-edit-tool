import Foundation

/// The film as one file (JSON). It holds what was chosen: the film's size and rate, the clips
/// it uses and the segments in order. Nothing that can be worked out from these is stored.
/// Of each clip it holds what is needed to know the file again and to show the film while the
/// file is missing.
public enum FilmFile {
    /// The format version this app writes. A file with a higher one is refused.
    public static let version = 1
    static let format = "video-edit-film"

    private struct Header: Codable {
        let format: String
        let version: Int
    }

    private struct Content: Codable {
        let format: String
        let version: Int
        let size: Size
        /// Missing in a film without clips: the first clip sets the rate.
        let rate: Rate?
        let clips: [Source]
        let segments: [Piece]
        /// The sound of the clips; missing when nothing is known about any.
        let sounds: [ClipEntry]?
        /// Missing when it is one more than the highest id of a segment.
        let nextSegment: Int?
        /// Missing while nothing about colour was chosen.
        let colour: Colour?
        /// Missing while the levels are the starting ones, as in a film saved before the app
        /// had any: such a film gets the starting values.
        let soundLevels: Levels?
    }

    private struct Levels: Codable {
        let levelled: Bool
        let target: Double
        let peak: Double
        let maxGain: Double
        let fadeIn: Double
        let fadeOut: Double
        let crossfade: Double
    }

    private struct Colour: Codable {
        /// A `BaseLook`, missing for the usual one.
        let base: String?
        let lut: String?
        let clips: [ColourEntry]?
    }

    private struct ColourEntry: Codable {
        let clip: String
        /// A `ClipColour`.
        let use: String
    }

    private struct ClipEntry: Codable {
        /// The clip's file.
        let clip: String
        /// What matching found, missing when the clip has no recording.
        let match: Match?
        /// What was set by hand.
        let hand: Hand?
    }

    private struct Recording: Codable {
        let path: String
        let bytes: Int64?
    }

    /// Of `offset` and `failed` exactly one is there: a failed measurement is never 0.
    private struct Match: Codable {
        let recording: Recording
        let offset: Double?
        let failed: String?
        let certainty: Double
    }

    private struct Hand: Codable {
        let recording: Recording
        let offset: Double?
        let failed: String?
        let typed: Double?
    }

    private struct Size: Codable {
        let width: Int
        let height: Int
    }

    private struct Rate: Codable {
        let frames: Int
        let seconds: Int
    }

    private struct Source: Codable {
        let path: String
        let bytes: Int64
        let frames: Int
        let width: Int
        let height: Int
        let sound: Bool
        /// Missing when the clip has the film's rate.
        let rate: Rate?
        /// Missing for a clip of one frame rate.
        let variable: Bool?
    }

    private struct Piece: Codable {
        /// Missing in a film saved before segments had ids: they are then numbered in order.
        let id: Int?
        /// Index into `clips`.
        let clip: Int
        let start: Int
        let count: Int
        /// A `Framing`, missing while the picture is as it is.
        let framing: String?
        /// The crossfade of the cut before, missing where it is the film's.
        let crossfade: Double?
    }

    /// `loose` and `looseColour` are what was set before the first clip, saved with a film
    /// that has no clips.
    public static func data(for film: Film?, loose: SoundBook = SoundBook(),
                            looseColour: FilmColour = FilmColour()) throws -> Data {
        var clips: [Clip] = []
        let segments = (film?.segments ?? []).map { segment in
            let index = clips.firstIndex(of: segment.clip) ?? {
                clips.append(segment.clip)
                return clips.count - 1
            }()
            return Piece(id: segment.id, clip: index, start: segment.start, count: segment.count,
                         framing: segment.framing == .asIs ? nil : segment.framing.rawValue,
                         crossfade: segment.crossfade)
        }
        let size = film?.size ?? .new
        let highest = film?.segments.map(\.id).max() ?? 0
        let content = Content(
            format: format, version: version, size: Size(width: size.width, height: size.height),
            rate: film.map { Rate(frames: $0.rate.frames, seconds: $0.rate.seconds) },
            clips: clips.map {
                Source(path: $0.url.path, bytes: $0.bytes, frames: $0.frameCount, width: $0.width,
                       height: $0.height, sound: $0.hasAudio,
                       rate: $0.rate == film?.rate ? nil : Rate(frames: $0.rate.frames, seconds: $0.rate.seconds),
                       variable: $0.variable ? true : nil)
            },
            segments: segments, sounds: entries(film?.sounds ?? loose),
            nextSegment: film.flatMap { $0.nextSegment == highest + 1 ? nil : $0.nextSegment },
            colour: stored(film?.colour ?? looseColour), soundLevels: film.flatMap { stored($0.levels) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(content)
    }

    /// The film in the data, nil for a film without clips. The clips are not looked for here:
    /// see `missingClips`. The film is built with the engine's edit operations.
    public static func film(from data: Data) throws -> Film? {
        try content(of: data).film
    }

    /// The sound a film without clips was saved with.
    public static func looseSounds(from data: Data) throws -> SoundBook {
        try content(of: data).loose
    }

    /// The colour choices a film without clips was saved with.
    public static func looseColour(from data: Data) throws -> FilmColour {
        let read = try content(of: data)
        return read.film == nil ? read.colour : FilmColour()
    }

    static func content(of data: Data) throws -> (film: Film?, loose: SoundBook, colour: FilmColour) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.format == format,
              header.version >= 1
        else { throw Failure("This is not a film of this app, or it is damaged.") }
        guard header.version <= version else {
            throw Failure("This film was saved by a newer version of the app. It was left as it is.")
        }
        let content: Content
        do {
            content = try decoder.decode(Content.self, from: data)
        } catch {
            throw Failure("The film file is damaged and cannot be read.")
        }
        // Saving writes only what this version knows, so anything else would be lost.
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(content))
        if let field = unknownField(in: try JSONSerialization.jsonObject(with: data), known: written) {
            throw Failure("This film holds \"\(field)\", which this version of the app does not know. "
                + "It was left as it is.")
        }

        let sounds = try book(content.sounds ?? [])
        let colour = try chosen(content.colour)
        guard let rate = content.rate else {
            guard content.segments.isEmpty else { throw Failure("The film file is damaged and cannot be read.") }
            return (nil, sounds, colour)
        }
        guard rate.frames > 0, rate.seconds > 0, rate.frames <= 10_000_000, rate.seconds <= 10_000_000 else { throw Failure("The film file names no frame rate.") }
        var film = Film(rate: FrameRate(rate.frames, rate.seconds))
        try film.apply(.setSize(FrameSize(width: content.size.width, height: content.size.height)))
        for piece in content.segments {
            guard content.clips.indices.contains(piece.clip) else {
                throw Failure("The film file is damaged and cannot be read.")
            }
            let source = content.clips[piece.clip]
            let own = source.rate.map { FrameRate($0.frames, $0.seconds) } ?? film.rate
            // The bounds keep the sums with frame numbers inside a whole number.
            guard own.frames > 0, own.seconds > 0, own.frames <= 10_000_000, own.seconds <= 10_000_000,
                  source.frames > 0, source.frames <= 100_000_000
            else { throw Failure("The film file is damaged and cannot be read.") }
            let clip = Clip(url: URL(fileURLWithPath: source.path), frameCount: source.frames, rate: own,
                            width: source.width, height: source.height, hasAudio: source.sound, bytes: source.bytes,
                            variable: source.variable ?? false)
            try film.apply(.append(clip, start: piece.start, count: piece.count))
            if let name = piece.framing {
                guard let framing = Framing(rawValue: name), let added = film.segments.last else {
                    throw Failure("The film file names a picture setting this version of the app does not know.")
                }
                try film.apply(.framing(added.id, framing))
            }
            if let seconds = piece.crossfade, let added = film.segments.last {
                try film.apply(.crossfade(added.id, seconds))
            }
        }
        let ids = content.segments.compactMap(\.id)
        // All or none: a file with some was not written by this app.
        if !ids.isEmpty || content.nextSegment != nil { try film.number(ids, next: content.nextSegment) }
        try film.apply(.sounds(sounds))
        try film.apply(.colours(colour))
        if let stored = content.soundLevels {
            var levels = SoundLevels()
            (levels.levelled, levels.target, levels.peak, levels.maxGain) =
                (stored.levelled, stored.target, stored.peak, stored.maxGain)
            (levels.fadeIn, levels.fadeOut, levels.crossfade) = (stored.fadeIn, stored.fadeOut, stored.crossfade)
            try film.apply(.levels(levels))
        }
        return (film, SoundBook(), colour)
    }

    private static func stored(_ levels: SoundLevels) -> Levels? {
        guard levels != SoundLevels() else { return nil }
        return Levels(levelled: levels.levelled, target: levels.target, peak: levels.peak, maxGain: levels.maxGain,
                      fadeIn: levels.fadeIn, fadeOut: levels.fadeOut, crossfade: levels.crossfade)
    }

    private static func stored(_ colour: FilmColour) -> Colour? {
        guard colour != FilmColour() else { return nil }
        let clips = colour.chosen.sorted { $0.key.path < $1.key.path }
            .map { ColourEntry(clip: $0.key.path, use: $0.value.rawValue) }
        return Colour(base: colour.base == .gen5 ? nil : colour.base.rawValue, lut: colour.creative?.path,
                      clips: clips.isEmpty ? nil : clips)
    }

    private static func chosen(_ stored: Colour?) throws -> FilmColour {
        var colour = FilmColour()
        if let name = stored?.base {
            guard let base = BaseLook(rawValue: name) else {
                throw Failure("The film file names a look this version of the app does not know.")
            }
            try colour.apply(.base(base))
        }
        if let path = stored?.lut { try colour.apply(.creative(URL(fileURLWithPath: path))) }
        for entry in stored?.clips ?? [] {
            guard let use = ClipColour(rawValue: entry.use) else {
                throw Failure("The film file is damaged and cannot be read.")
            }
            try colour.apply(.clip(URL(fileURLWithPath: entry.clip), use))
        }
        return colour
    }

    private static func entries(_ book: SoundBook) -> [ClipEntry]? {
        func recording(_ url: URL) -> Recording { Recording(path: url.path, bytes: book.bytes[url]) }
        func offset(_ measured: MeasuredOffset) -> (Double?, String?) {
            switch measured {
            case .seconds(let seconds): (seconds, nil)
            case .failed(let reason): (nil, reason)
            }
        }
        let entries = book.clips.sorted { $0.key.path < $1.key.path }.map { clip, sound in
            ClipEntry(
                clip: clip.path,
                match: sound.match.map {
                    Match(recording: recording($0.recording), offset: offset($0.measured).0,
                          failed: offset($0.measured).1, certainty: $0.certainty)
                },
                hand: sound.hand.map {
                    Hand(recording: recording($0.recording), offset: offset($0.measured).0,
                         failed: offset($0.measured).1, typed: $0.typed)
                })
        }
        return entries.isEmpty ? nil : entries
    }

    private static func book(_ entries: [ClipEntry]) throws -> SoundBook {
        var clips: [URL: ClipSound] = [:], bytes: [URL: Int64] = [:]
        func url(_ recording: Recording) -> URL {
            let url = URL(fileURLWithPath: recording.path)
            bytes[url] = recording.bytes
            return url
        }
        func measured(_ offset: Double?, _ failed: String?) throws -> MeasuredOffset {
            switch (offset, failed) {
            case (let seconds?, nil): .seconds(seconds)
            case (nil, let reason?): .failed(reason)
            default: throw Failure("The film file is damaged and cannot be read.")
            }
        }
        for entry in entries {
            clips[URL(fileURLWithPath: entry.clip)] = ClipSound(
                match: try entry.match.map {
                    SoundMatch(recording: url($0.recording), measured: try measured($0.offset, $0.failed),
                               certainty: $0.certainty)
                },
                hand: try entry.hand.map {
                    HandSound(recording: url($0.recording), measured: try measured($0.offset, $0.failed),
                              typed: $0.typed)
                })
        }
        return SoundBook(clips: clips, bytes: bytes)
    }

    /// The first field of `file` that `known` does not have, at any depth.
    private static func unknownField(in file: Any, known: Any) -> String? {
        if let file = file as? [String: Any], let known = known as? [String: Any] {
            for key in file.keys.sorted() {
                guard let value = file[key], !(value is NSNull) else { continue }
                guard let match = known[key] else { return key }
                if let field = unknownField(in: value, known: match) { return field }
            }
        }
        if let file = file as? [Any], let known = known as? [Any] {
            for (value, match) in zip(file, known) {
                if let field = unknownField(in: value, known: match) { return field }
            }
        }
        return nil
    }
}
