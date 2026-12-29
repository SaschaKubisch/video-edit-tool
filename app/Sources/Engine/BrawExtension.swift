import Foundation

/// Why no `.braw` clip opens: Blackmagic's media extension is not there or not enabled.
public enum BrawExtensionProblem: Equatable, Sendable {
    case missing
    case turnedOff

    private static let setting = "System Settings, General, Login Items & Extensions, Media Extensions"

    public var message: String {
        switch self {
        case .missing:
            "The Blackmagic media extension is not installed, so .braw clips cannot open. "
                + "Install Blackmagic RAW 6.1, start Blackmagic RAW Player once, then turn it on in \(Self.setting)."
        case .turnedOff:
            "The Blackmagic media extension appears to be turned off, so .braw clips cannot open. "
                + "Turn it on in \(Self.setting)."
        }
    }
}

/// The rule: a problem is named only when the folder has `.braw` clips and none opens.
/// `referenceOpens` says whether Blackmagic's own benchmark clip opens, nil when it is not there.
public func brawExtensionProblem(_ entries: [ClipEntry], installed: Bool, referenceOpens: Bool?) -> BrawExtensionProblem? {
    let braw = entries.filter { $0.url.pathExtension.lowercased() == "braw" }
    guard !braw.isEmpty, braw.allSatisfy({ $0.clip == nil }), referenceOpens != true else { return nil }
    return installed ? .turnedOff : .missing
}

/// The same rule, with the facts taken from this Mac.
public func detectBrawExtensionProblem(_ entries: [ClipEntry]) async -> BrawExtensionProblem? {
    let installed = brawExtensionIsInstalled()
    // Only ask for the reference clip when the answer depends on it.
    guard brawExtensionProblem(entries, installed: installed, referenceOpens: nil) != nil else { return nil }
    let reference = URL(fileURLWithPath:
        "/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw")
    var opens: Bool?
    if FileManager.default.fileExists(atPath: reference.path) {
        opens = await readClip(reference).clip != nil
    }
    return brawExtensionProblem(entries, installed: installed, referenceOpens: opens)
}

/// A Blackmagic format reader extension inside an app in /Applications. Installed, not enabled.
private func brawExtensionIsInstalled() -> Bool {
    let files = FileManager.default
    func contents(_ url: URL) -> [URL] { (try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
    let roots = ["/Applications", NSHomeDirectory() + "/Applications"].map { URL(fileURLWithPath: $0) }
    let apps = roots.flatMap(contents).flatMap { $0.pathExtension == "app" ? [$0] : contents($0).filter { $0.pathExtension == "app" } }
    return apps.contains { app in
        contents(app.appendingPathComponent("Contents/Extensions")).contains { appex in
            guard let info = NSDictionary(contentsOf: appex.appendingPathComponent("Contents/Info.plist")),
                  let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                  attributes["EXExtensionPointIdentifier"] as? String == "com.apple.mediaextension.formatreader"
            else { return false }
            return (appex.path + "\(info["CFBundleIdentifier"] ?? "")").lowercased().contains("braw")
        }
    }
}
