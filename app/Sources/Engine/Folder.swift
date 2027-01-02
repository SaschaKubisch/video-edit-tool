import Foundation

/// One file of the clip list: a clip, or the reason why it does not open.
public struct ClipEntry: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        case clip(Clip)
        case unreadable(String)
    }

    public let url: URL
    public let content: Content
    /// The system's message and codes behind a reason, for those who want them.
    public let detail: String?
    /// What the file says about its colours; nil for a file that does not open.
    public let gamma: Gamma?

    public init(url: URL, content: Content, detail: String? = nil, gamma: Gamma? = nil) {
        self.gamma = gamma
        self.url = url
        self.content = content
        self.detail = detail
    }

    public var id: URL { url }
    public var name: String { url.lastPathComponent }
    public var clip: Clip? { if case .clip(let clip) = content { clip } else { nil } }
    public var reason: String? { if case .unreadable(let reason) = content { reason } else { nil } }
}

public typealias ClipOpener = @Sendable (URL) async throws -> Clip

public let clipExtensions: Set<String> = ["braw", "mov", "mp4"]

/// The `.braw`, `.mov` and `.mp4` files directly in the folder, by name. Hidden files are
/// left out: macOS writes a `._name` file beside each file on some drives.
public func clipFiles(in folder: URL) throws -> [URL] {
    try FileManager.default
        .contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        .filter { url in
            clipExtensions.contains(url.pathExtension.lowercased()) && !url.lastPathComponent.hasPrefix(".")
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}

/// Opens one file. A failed open is tried once more: the first open after the Blackmagic
/// extension was turned on has failed once and then worked.
public func readClip(_ url: URL, open: ClipOpener = openClip) async -> ClipEntry {
    do {
        let clip: Clip
        do {
            clip = try await open(url)
        } catch {
            try Task.checkCancellation()
            clip = try await open(url)
        }
        return ClipEntry(url: url, content: .clip(clip), gamma: await readGamma(url))
    } catch {
        let problem = clipProblem(error)
        return ClipEntry(url: url, content: .unreadable(problem.reason), detail: problem.detail)
    }
}

/// Reads the folder into the clip list, one file after the other. `onEntry` gets each entry
/// as it is read, with the number of files. With `limit`, only that many files are opened,
/// spread evenly over the folder.
public func readFolder(
    _ folder: URL, limit: Int? = nil, open: ClipOpener = openClip,
    onEntry: (@Sendable (ClipEntry, Int) async -> Void)? = nil
) async throws -> [ClipEntry] {
    var files = try clipFiles(in: folder)
    if let limit, limit > 0, files.count > limit {
        files = (0..<limit).map { files[$0 * files.count / limit] }
    }
    var entries: [ClipEntry] = []
    for url in files {
        try Task.checkCancellation()
        let entry = await readClip(url, open: open)
        entries.append(entry)
        await onEntry?(entry, files.count)
    }
    return entries
}
