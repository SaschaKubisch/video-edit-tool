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
    }

    private struct Piece: Codable {
        /// Index into `clips`.
        let clip: Int
        let start: Int
        let count: Int
    }

    public static func data(for film: Film?) throws -> Data {
        var clips: [Clip] = []
        let segments = (film?.segments ?? []).map { segment in
            let index = clips.firstIndex(of: segment.clip) ?? {
                clips.append(segment.clip)
                return clips.count - 1
            }()
            return Piece(clip: index, start: segment.start, count: segment.count)
        }
        let size = film?.size ?? .new
        let content = Content(
            format: format, version: version, size: Size(width: size.width, height: size.height),
            rate: film.map { Rate(frames: $0.rate.frames, seconds: $0.rate.seconds) },
            clips: clips.map {
                Source(path: $0.url.path, bytes: $0.bytes, frames: $0.frameCount, width: $0.width,
                       height: $0.height, sound: $0.hasAudio)
            },
            segments: segments)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(content)
    }

    /// The film in the data, nil for a film without clips. The clips are not looked for here:
    /// see `missingClips`. The film is built with the engine's edit operations.
    public static func film(from data: Data) throws -> Film? {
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

        guard let rate = content.rate else {
            guard content.segments.isEmpty else { throw Failure("The film file is damaged and cannot be read.") }
            return nil
        }
        guard rate.frames > 0, rate.seconds > 0 else { throw Failure("The film file names no frame rate.") }
        var film = Film(rate: FrameRate(rate.frames, rate.seconds))
        try film.apply(.setSize(FrameSize(width: content.size.width, height: content.size.height)))
        for piece in content.segments {
            guard content.clips.indices.contains(piece.clip) else {
                throw Failure("The film file is damaged and cannot be read.")
            }
            let source = content.clips[piece.clip]
            let clip = Clip(url: URL(fileURLWithPath: source.path), frameCount: source.frames, rate: film.rate,
                            width: source.width, height: source.height, hasAudio: source.sound, bytes: source.bytes)
            try film.apply(.append(clip, start: piece.start, count: piece.count))
        }
        return film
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
