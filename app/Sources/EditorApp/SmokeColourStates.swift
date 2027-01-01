import AVFoundation
import AppKit
import Engine

/// smoke.sh colour: the colour states of the window, on generated clips that say what they
/// are as a camera does. The two makers' LUTs are the installed ones.
extension Smoke.Run {
    mutating func colourStates(folder: URL) async throws {
        model.open(folder)
        try await wait("the colour clips") { if case .read = model.folder { true } else { false } }
        let kinds = model.entries.map { "\($0.name) \($0.gamma?.kind.rawValue ?? "-")" }
        check(kinds == ["log.mov log", "unknown.mov unknown", "video.mov converted"], "colour: \(kinds)")

        try await choose("video.mov")
        let recorded = try await middle()
        try await choose("log.mov")
        let graded = try await middle()
        check(differ(graded, recorded), "colour: the log clip gets the look \(graded), video does not \(recorded)")
        try await shot("walkthrough-60-colour-log")

        try await choose("unknown.mov")
        let asShot = try await middle()
        check(!differ(asShot, recorded), "colour: an unknown clip is shown as recorded \(asShot)")
        try await shot("walkthrough-61-colour-asks")

        let clip = try require(model.selected?.clip, "unknown.mov")
        model.setColour(.log, of: clip)
        try await ready()
        let marked = try await middle()
        check(differ(marked, asShot), "colour: marked as camera log it gets the look \(marked)")
        check(model.undoTitle.contains("Set Clip Colour"), "colour: \(model.undoTitle)")
        try await shot("walkthrough-62-colour-marked")

        // The choice was made before the film had a clip; it goes with the first one.
        try await choose("log.mov")
        model.addToTimeline()
        try await choose("video.mov")
        model.addToTimeline()
        check(model.film?.colour.chosen[clip.url] == .log, "colour: the choice is in the film")

        model.selection = nil
        model.movePlayhead(to: 12)
        try await ready()
        let gen5 = try await middle()
        model.setBaseLook(.arri)
        try await ready()
        let arri = try await middle()
        check(differ(arri, gen5), "colour: the ARRI look \(arri) is another than Gen 5 \(gen5)")
        check(model.undoTitle.contains("Change Look"), "colour: \(model.undoTitle)")
        try await shot("walkthrough-63-colour-arri")

        // A LUT of the user's own that swaps red and blue, so that it can be seen.
        let lut = folder.deletingLastPathComponent().appendingPathComponent("swap.cube")
        var lines = ["LUT_3D_SIZE 2"]
        for blue in 0..<2 {
            for green in 0..<2 {
                for red in 0..<2 { lines.append("\(blue) \(green) \(red)") }
            }
        }
        try lines.joined(separator: "\n").write(to: lut, atomically: true, encoding: .utf8)
        model.setCreative(lut)
        try await ready()
        let both = try await middle()
        check(differ(both, arri) && abs(both.x - arri.z) <= 6, "colour: the LUT goes on top, \(both)")
        try await shot("walkthrough-64-colour-lut")
        model.movePlayhead(to: 130)
        try await ready()
        let plain = try await middle()
        check(!differ(plain, try await recordedFrame(130 - 120)), "colour: the LUT leaves normal video alone \(plain)")
        model.movePlayhead(to: 12)
        try await ready()

        model.undo()
        try await ready()
        check(model.film?.colour.creative == nil, "colour: undo takes the LUT off")
        model.undo(redo: true)
        try await ready()
        check(model.film?.colour.creative == lut, "colour: redo puts it back")

        model.setCreative(folder.appendingPathComponent("video.mov"))
        check(model.colourNotice?.contains("cannot be used") == true && model.film?.colour.creative == lut,
              "colour: a file that is no LUT is refused (\(model.colourNotice ?? "no reason"))")
        model.colourNotice = nil

        try FileManager.default.removeItem(at: lut)
        model.setBaseLook(.gen5)
        try await wait("the missing LUT") { model.viewer.state != .opening }
        if case .failed(let reason) = model.viewer.state {
            check(reason.contains("swap.cube") && reason.contains("missing"), "colour: \(reason)")
        } else {
            check(false, "colour: a missing LUT shows no picture, not one without it")
        }
        try await shot("walkthrough-65-colour-lut-missing")
        model.setCreative(nil)
        try await ready()

        try await choose("unknown.mov")
        let unknown = try require(model.selected?.clip, "unknown.mov")
        model.setColour(nil, of: unknown)
        try await ready()
        model.addToTimeline()
        let export = ExportModel(model: model)
        model.exporting = export
        try await wait("the export sheet") { window?.attachedSheet != nil }
        check(export.colourNote?.contains("unknown.mov") == true, "colour: \(export.colourNote ?? "no note")")
        try await shot("walkthrough-66-colour-export")
        model.exporting = nil
    }

    private func require<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw Failure("no \(what)") }
        return value
    }

    private func ready() async throws {
        // The viewer starts to rebuild at once; give it the turn to say so.
        try await Task.sleep(for: .milliseconds(100))
        try await wait("the viewer") { model.viewer.state == .ready && !model.viewer.seeking }
    }

    private func choose(_ name: String) async throws {
        model.selection = model.entries.first { $0.name == name }?.url
        try await ready()
    }

    /// The colour in the middle of the picture the viewer's composition draws at the playhead.
    private func middle() async throws -> SIMD3<Int> {
        let composed = try require(model.viewer.composed, "composition")
        let generator = AVAssetImageGenerator(asset: composed.composition)
        generator.videoComposition = composed.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return pixel(try await generator.image(at: model.viewer.rate.time(ofFrame: model.viewer.frame)).image)
    }

    /// The same of video.mov's own file, without the app.
    private func recordedFrame(_ frame: Int) async throws -> SIMD3<Int> {
        let clip = try require(model.entries.first { $0.name == "video.mov" }?.clip, "video.mov")
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return pixel(try await generator.image(at: clip.rate.time(ofFrame: frame)).image)
    }

    private func pixel(_ image: CGImage) -> SIMD3<Int> {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: image.colorSpace!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2,
                                           width: image.width, height: image.height))
        }
        return SIMD3(Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    private func differ(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Bool {
        max(Swift.abs(a.x - b.x), Swift.abs(a.y - b.y), Swift.abs(a.z - b.z)) > 8
    }
}
