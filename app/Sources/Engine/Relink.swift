import Foundation

/// A clip of the film whose file is not where the film expects it, and why.
public struct MissingClip: Equatable, Identifiable, Sendable {
    public let clip: Clip
    public let reason: String

    public init(clip: Clip, reason: String) {
        self.clip = clip
        self.reason = reason
    }

    public var id: URL { clip.url }
}

/// What a search of a folder gave: the clips found, and the files with a clip's name that
/// were not taken.
public struct Search: Sendable {
    public struct Found: Sendable {
        public let missing: Clip
        public let file: Clip
    }

    public var found: [Found] = []
    public var refused: [MissingClip] = []
}

/// Why `file` is not the clip the film recorded, or nil when its name, length and size fit.
/// Names are compared without regard to upper and lower case, as macOS does.
public func misfit(_ file: Clip, for recorded: Clip) -> String? {
    if file.name.compare(recorded.name, options: .caseInsensitive) != .orderedSame {
        return "has another name"
    }
    // A film saved before the app knew varying frame rates counted such a file otherwise.
    // Its length in seconds and in bytes still tells the file.
    let countedOtherwise = file.variable && !recorded.variable && file.bytes == recorded.bytes
        && abs(file.seconds - recorded.seconds) < 0.1
    if !countedOtherwise, file.frameCount != recorded.frameCount || file.rate != recorded.rate {
        return "has another length: \(file.rate.timecode(ofFrame: file.frameCount)), "
            + "the film's clip has \(recorded.rate.timecode(ofFrame: recorded.frameCount))"
    }
    if file.width != recorded.width || file.height != recorded.height {
        return "has another picture size: \(file.width)x\(file.height), "
            + "the film's clip has \(recorded.width)x\(recorded.height)"
    }
    if file.bytes != recorded.bytes {
        return "has another file size: \(file.bytes) bytes, the film's clip has \(recorded.bytes)"
    }
    return nil
}

/// Why the file at `url` cannot stand for the clip, or nil when it can.
private func problem(at url: URL, for clip: Clip, open: ClipOpener) async -> (String?, Clip?) {
    let entry = await readClip(url, open: open)
    guard let file = entry.clip else { return ("cannot be opened. \(entry.reason ?? "")", nil) }
    return (misfit(file, for: clip), file)
}

/// The clips of the film whose files are gone or are not the recorded ones.
public func missingClips(of film: Film, open: ClipOpener = openClip) async -> [MissingClip] {
    var missing: [MissingClip] = []
    for clip in film.clips {
        let folder = clip.url.deletingLastPathComponent().path
        if !FileManager.default.fileExists(atPath: clip.url.path) {
            missing.append(MissingClip(clip: clip, reason: "Not found in \(folder)."))
        } else if let reason = await problem(at: clip.url, for: clip, open: open).0 {
            missing.append(MissingClip(clip: clip, reason: "The file in \(folder) \(reason)."))
        }
    }
    return missing
}

/// Looks for the clips by name directly in `folder`, which may be a link.
public func findClips(_ clips: [Clip], in folder: URL, open: ClipOpener = openClip) async throws -> Search {
    let files = try clipFiles(in: folder.resolvingSymlinksInPath())
    var search = Search()
    for clip in clips {
        let named = files.filter { $0.lastPathComponent.compare(clip.name, options: .caseInsensitive) == .orderedSame }
        // On a volume that tells upper and lower case apart there may be several.
        guard let url = named.first(where: { $0.lastPathComponent == clip.name }) ?? named.first else { continue }
        let (reason, file) = await problem(at: url, for: clip, open: open)
        if let reason {
            search.refused.append(MissingClip(clip: clip, reason: "\(url.lastPathComponent) in "
                + "\(folder.lastPathComponent) \(reason)."))
        } else if let file {
            search.found.append(Search.Found(missing: clip, file: file))
        }
    }
    return search
}

/// The segments with the clip at `missing` replaced by the found file, for `FilmEdit.relink`.
func relinked(_ segments: [Segment], _ missing: URL, to file: Clip) throws -> [Segment] {
    guard segments.contains(where: { $0.clip.url == missing }) else {
        throw Failure("The film has no clip \(missing.lastPathComponent).")
    }
    return try segments.map { segment in
        guard segment.clip.url == missing else { return segment }
        if let reason = misfit(file, for: segment.clip) { throw Failure("\(file.name) \(reason).") }
        var moved = segment
        moved.clip = file
        return moved
    }
}
