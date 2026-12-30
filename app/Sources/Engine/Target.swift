import Foundation

/// About the size of the exported file in bytes.
public func exportBytes(_ film: Film) -> Int64 {
    let seconds = Double(film.frameCount) / film.rate.perSecond
    return Int64(seconds * Double(exportVideoBitRate + exportSoundBitRate) / 8 * 1.1)
}

/// The free space on the volume of `folder`, in bytes.
public func freeSpace(at folder: URL) -> Int64 {
    // The first counts what macOS can clear for a user's file; it is 0 on some drives.
    let values = try? URL(fileURLWithPath: folder.path).resourceValues(
        forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
    return max(values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeAvailableCapacity ?? 0))
}

/// The extensions that only originals have: an export is always an .mp4.
private let originalExtensions: Set<String> = ["braw", "wav", "flac", "aiff", "aif"]

/// Why the film may not be written to `target`, or nil when it may (invariant I1).
///
/// A folder holds originals when a clip of the film lies in it, when it is one of
/// `protected` (the app gives the folder that is open), or when it has a .braw file
/// or a recording. Nothing is written into such a folder or into any folder inside it.
public func refusal(for target: URL, of film: Film, protecting protected: [URL] = []) -> String? {
    guard target.pathExtension.lowercased() == "mp4" else { return "The file name must end in .mp4." }
    let files = FileManager.default
    var isFolder: ObjCBool = false
    let folder = target.deletingLastPathComponent().resolvingSymlinksInPath()
    guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
        return "The folder \(folder.path) does not exist."
    }
    return originalsRefusal(for: target, clips: film.clips.map(\.url) + film.sounds.referenced, protecting: protected)
}

/// The part of the rule that holds for every file the app writes, the export and the film
/// file alike: nil unless `target` lies in or below a folder that holds originals.
public func originalsRefusal(for target: URL, clips: [URL], protecting protected: [URL] = []) -> String? {
    let files = FileManager.default
    var folder = target.deletingLastPathComponent().resolvingSymlinksInPath()
    // Compared by identity: another spelling of the same folder is the same folder.
    func identity(_ url: URL) -> NSObject? {
        let fresh = URL(fileURLWithPath: url.resolvingSymlinksInPath().path)
        return (try? fresh.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }
    let originals = (protected + clips.map { $0.resolvingSymlinksInPath().deletingLastPathComponent() })
        .compactMap(identity)
    while true {
        let holds = originals.contains { $0.isEqual(identity(folder)) }
            || ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).contains { name in
                !name.hasPrefix(".") && originalExtensions.contains((name as NSString).pathExtension.lowercased())
            }
        if holds {
            return "\(folder.lastPathComponent) holds original recordings. Choose a folder outside it."
        }
        if folder.path == "/" { return nil }
        folder = folder.deletingLastPathComponent()
    }
}
