import AVFoundation
import AppKit
import Engine
import ImageIO
import UniformTypeIdentifiers

/// The colour parts of the smoke run.
extension Smoke.Run {
    /// check-real.sh colour: what every clip of the folder says about its gamma, and one frame
    /// of three log clips as the app draws it, with and without the look, for the comparison
    /// with the Python tool. The clips are only read.
    mutating func colourReal(folder: URL, out: URL) async throws {
        let files = try clipFiles(in: folder).filter { $0.pathExtension.lowercased() == "braw" }
        var said: [String: Int] = [:]
        var log: [URL] = []
        for file in files {
            let gamma = await readGamma(file)
            said["\(gamma.kind.rawValue): \(gamma.note)", default: 0] += 1
            if gamma.kind == .log { log.append(file) }
            // A clip whose file cannot be read is named, with what the app's list says of it.
            if gamma.note == "the file cannot be read" {
                let entry = await readClip(file)
                print("smoke:        cannot be read: \(entry.name), \(entry.reason ?? "it opens as a clip")"
                    + (entry.detail.map { " (\($0))" } ?? ""))
            }
        }
        for (what, count) in said.sorted(by: { $0.key < $1.key }) {
            print("smoke:        \(count) of \(files.count) .braw clips are \(what)")
        }
        // Three clips spread over the folder, the middle frame of each. A clip that does not
        // open, such as an unfinished one, is passed over.
        var chosen: [Clip] = []
        for index in [0, log.count / 2, log.count - 1] where log.indices.contains(index) {
            if let clip = try? await openClip(log[index]), !chosen.contains(clip) { chosen.append(clip) }
        }
        guard chosen.count == 3 else {
            return check(false, "colour: three log clips open (\(chosen.count) of \(log.count))")
        }
        var lines: [String] = []
        for clip in chosen {
            let frame = clip.frameCount / 2
            // The clip's own size, so that nothing is scaled before the comparison.
            var film = Film(rate: clip.rate, size: FrameSize(width: clip.width, height: clip.height))
            try film.apply(.append(clip, start: frame, count: 1))
            var pictures: [String] = []
            for (name, use) in [("look", nil), ("recorded", ClipColour.asRecorded)] {
                try film.apply(.colour(.clip(clip.url, use)))
                let composed = try await composition(for: film)
                check((composed.videoComposition != nil) == (use == nil),
                      "colour: \(clip.name) \(name == "look" ? "goes through the look" : "is left as recorded")")
                let generator = AVAssetImageGenerator(asset: composed.composition)
                generator.videoComposition = composed.videoComposition
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
                let image = try await generator.image(at: .zero).image
                let file = out.appendingPathComponent("\(clip.url.deletingPathExtension().lastPathComponent)-\(name).png")
                guard let png = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
                else { throw Failure("cannot write \(file.path)") }
                CGImageDestinationAddImage(png, image, nil)
                guard CGImageDestinationFinalize(png) else { throw Failure("cannot write \(file.path)") }
                pictures.append(file.path)
            }
            lines.append(([clip.url.path, String(frame)] + pictures).joined(separator: "\t"))
        }
        try (lines.joined(separator: "\n") + "\n")
            .write(to: out.appendingPathComponent("frames.tsv"), atomically: true, encoding: .utf8)
    }
}
