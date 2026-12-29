import AVFoundation
import UniformTypeIdentifiers
import VideoToolbox

public struct ProbeResult {
    public let lines: [String]
    public let ok: Bool
}

/// Media extensions found inside apps in /Applications and ~/Applications.
/// A file system check: it says "installed", not "enabled".
public func installedMediaExtensions() -> [(path: String, point: String, info: String)] {
    let fm = FileManager.default
    var apps: [URL] = []
    for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
        for entry in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil)) ?? [] {
            if entry.pathExtension == "app" {
                apps.append(entry)
            } else {
                apps += ((try? fm.contentsOfDirectory(at: entry, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.pathExtension == "app" }
            }
        }
    }
    var found: [(String, String, String)] = []
    for app in apps {
        for folder in ["Contents/Extensions", "Contents/PlugIns"] {
            for ext in (try? fm.contentsOfDirectory(at: app.appendingPathComponent(folder), includingPropertiesForKeys: nil)) ?? [] {
                guard let info = NSDictionary(contentsOf: ext.appendingPathComponent("Contents/Info.plist")),
                      let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                      let point = attributes["EXExtensionPointIdentifier"] as? String,
                      point.hasPrefix("com.apple.mediaextension.")
                else { continue }
                found.append((ext.path, point, "\(attributes)"))
            }
        }
    }
    return found
}

private func pluginkit(_ point: String) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
    process.arguments = ["-m", "-v", "-p", point]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return "pluginkit failed: \(error)" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "(no output)" : text
}

public func probe(_ url: URL) async -> ProbeResult {
    var lines = ["file: \(url.path)"]
    let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
    lines.append("content type: \(type?.identifier ?? "unknown")")

    let extensions = installedMediaExtensions()
    let isBraw = url.pathExtension.lowercased() == "braw"
    let forBraw = extensions.filter { ($0.path + $0.info).lowercased().contains("braw") || $0.path.lowercased().contains("blackmagic") }
    lines.append("media extensions inside apps in /Applications: \(extensions.count)")
    for e in extensions { lines.append("  \(e.point): \(e.path)") }
    lines.append("Blackmagic/.braw media extension installed: \(forBraw.isEmpty ? "none found" : "yes")")
    for kind in ["formatreader", "videodecoder", "rawprocessor"] {
        lines.append("pluginkit \(kind): \(pluginkit("com.apple.mediaextension.\(kind)"))")
    }

    var ok = false
    var reason: String?
    let asset = AVURLAsset(url: url)
    do {
        let (tracks, duration, playable) = try await asset.load(.tracks, .duration, .isPlayable)
        lines.append("opens: yes")
        lines.append("tracks: \(tracks.map { $0.mediaType.rawValue }.joined(separator: ", "))")
        lines.append(String(format: "duration: %.3f s", duration.seconds))
        lines.append("playable: \(playable)")
        if let p = asset.mediaExtensionProperties {
            lines.append("format reader extension: \(p.extensionIdentifier) (\(p.extensionName), in \(p.containingBundleName))")
        } else {
            lines.append("format reader extension: none (built-in reader)")
        }
        var decodable = false
        if let video = tracks.first(where: { $0.mediaType == .video }) {
            let (size, rate, formats, canDecode) = try await video.load(.naturalSize, .nominalFrameRate, .formatDescriptions, .isDecodable)
            decodable = canDecode
            lines.append("size: \(Int(size.width))x\(Int(size.height))")
            lines.append(String(format: "frame rate: %.3f", rate))
            for format in formats {
                lines.append("codec: \(fourCC(format.mediaSubType.rawValue))")
                lines.append("decoder extension: \(decoderExtension(format))")
            }
            lines.append("decodable: \(canDecode)")
        } else {
            reason = "the file has no video track"
        }
        if let audio = tracks.first(where: { $0.mediaType == .audio }) {
            for format in try await audio.load(.formatDescriptions) {
                let d = format.audioStreamBasicDescription
                lines.append("audio: \(fourCC(format.mediaSubType.rawValue)), \(Int(d?.mSampleRate ?? 0)) Hz, \(d?.mChannelsPerFrame ?? 0) channels")
            }
        } else {
            lines.append("audio: none")
        }
        if reason == nil && !(decodable && playable) {
            reason = "the file opens but decodable=\(decodable), playable=\(playable)"
        }
        ok = reason == nil
    } catch {
        lines.append("opens: no")
        reason = describe(error)
        if isBraw && forBraw.isEmpty {
            reason! += ". No .braw media extension was found: install Blackmagic RAW 6.1 and enable its media extensions."
        } else if isBraw {
            reason! += ". An extension is installed: check that it is enabled in System Settings, General, Login Items & Extensions, Media Extensions."
        }
    }
    lines.append(ok ? "result: OK" : "result: FAILED: \(reason ?? "unknown")")
    return ProbeResult(lines: lines, ok: ok)
}

private func decoderExtension(_ format: CMFormatDescription) -> String {
    do {
        let p = try VTVideoDecoderExtensionProperties(format)
        return p[.extensionIdentifier] as? String ?? "\(p)"
    } catch {
        let status = (error as NSError).code
        if status == Int(kVTCouldNotFindExtensionErr) { return "none" }
        if status == Int(kVTExtensionDisabledErr) { return "found but DISABLED" }
        return describe(error)
    }
}
