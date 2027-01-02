import AVFoundation
import AppKit
import Engine
import FilmDocuments

/// `smoke.sh levels`: the film's sound values and the crossfade of one cut are typed into the
/// window, undone, saved, opened again and exported. The script then measures the file.
extension Smoke.Run {
    mutating func levels(folder: URL, out: URL) async throws {
        ignoreOthers()
        model.viewer.player.isMuted = true
        model.open(folder)
        try await wait("the clips", seconds: 60) { if case .read = model.folder { true } else { false } }
        // The measuring state is held, to be looked at.
        final class Gate { var release = false }
        let gate = Gate()
        model.viewer.beforeMeasuring = {
            while !gate.release { try? await Task.sleep(for: .milliseconds(20)) }
        }
        for name in ["loud.mov", "quiet.mov"] {
            guard let entry = model.entries.first(where: { $0.name == name }), entry.clip != nil else {
                throw Failure("no clip \(name)")
            }
            model.selection = entry.url
            try await wait("\(name) in the viewer", seconds: 30) { model.viewer.state == .ready }
            model.addToTimeline()
        }
        check(model.film?.segments.count == 2 && model.film?.levels == SoundLevels(),
              "levels: two clips, the starting values")

        model.selection = nil
        model.movePlayhead(to: 0)
        try await filmShown()
        try await wait("the measuring to start") { model.viewer.measuring != nil }
        try await press("levels")
        check(model.levelsShown, "levels: a click opens the sound levels")
        try await shot("walkthrough-80-levels-measuring")
        gate.release = true
        model.viewer.beforeMeasuring = nil
        try await measured()
        check(model.viewer.mix?.complete == true, "levels: measured, the window no longer says so")
        try await shot("walkthrough-81-levels-measured")

        try await type("-18", into: "target")
        try await type("2", into: "fade-in")
        try await type("3", into: "fade-out")
        try await type("0.8", into: "crossfade")
        let values = model.film!.levels
        check(values.target == -18 && values.fadeIn == 2 && values.fadeOut == 3 && values.crossfade == 0.8,
              "levels: the typed values are the film's")
        check(model.undoTitle == "Undo Set Sound Levels", "levels: \(model.undoTitle)")
        try await measured()
        try await shot("walkthrough-82-levels-changed")

        // A value outside its range is refused and said.
        try await type("40", into: "gain")
        check(model.film!.levels.maxGain == 12 && model.levelsNotice != nil,
              "levels: 40 dB of gain is refused (\(model.levelsNotice ?? "no reason"))")
        try await shot("walkthrough-83-levels-refused")

        // The cut between the two: the second clip is selected, then its field typed in.
        try await pickSecondClip()
        check(model.selectedSegment == 2, "levels: the second clip is selected")
        try await type("1.5", into: "cut")
        check(model.film?.segment(2)?.crossfade == 1.5 && model.undoTitle == "Undo Set Crossfade",
              "levels: the cut has its own crossfade, \(model.film?.segment(2)?.crossfade ?? -1) s")
        try await measured()
        try await shot("walkthrough-84-levels-cut")

        try await shortcut(["z"], .maskCommand)
        try await filmShown()
        check(model.film?.segment(2)?.crossfade == nil && model.film?.levels == values,
              "levels: undo takes the cut's crossfade back and nothing else")
        try await shot("walkthrough-85-levels-undone")
        try await shortcut(["z"], [.maskCommand, .maskShift])
        try await filmShown()
        check(model.film?.segment(2)?.crossfade == 1.5, "levels: redo brings it again")

        let saved = model.film!
        let file = out.appendingPathComponent("levels.videoedit")
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            model.document!.save(to: file, ofType: FilmDocument.type, for: .saveAsOperation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        model.newFilm()
        try await wait("the new film") { model.film == nil }
        model.openFilm(file)
        try await wait("the saved film") { model.film != nil && model.missing.isEmpty }
        check(model.film == saved, "levels: saved and opened again, the same values")
        model.movePlayhead(to: 0)
        try await filmShown()
        try await measured()
        model.levelsShown = true
        try await pickSecondClip()
        try await shot("walkthrough-86-levels-reopened")

        // The export measures with a meter of its own here, so that its measuring shows.
        let export = ExportModel(model: model)
        model.exporting = export
        try await wait("the export sheet") { window?.attachedSheet != nil }
        export.folder = out
        export.name = "levels"
        export.meter = SoundMeter()
        let hold = DispatchSemaphore(value: 0)
        export.atMeasuring = { if $0 >= 1 { hold.wait() } }
        export.start()
        try await wait("the measuring in the sheet", seconds: 60) { export.state == .measuring(1) }
        try await shot("walkthrough-87-levels-export-measuring")
        check(!FileManager.default.fileExists(atPath: export.target.path), "levels: nothing is written while measuring")
        hold.signal()
        try await wait("the export", seconds: 180) { !export.running }
        guard case .done(let written, _, _) = export.state else { throw Failure("the export: \(export.state)") }
        print("smoke:        exported \(written.lastPathComponent)")
        try await shot("walkthrough-88-levels-exported")
        model.exporting = nil
        try await wait("the sheet to close") { window?.attachedSheet == nil }

        // Invariant I2: the viewer plays with the gains the export wrote with.
        try await measured()
        guard let composed = model.viewer.composed, let mix = model.viewer.mix else { throw Failure("no composition") }
        // The app's own export asks the meter the viewer asked.
        let shared = await SoundMeter.shared.mix(for: composed.sound)
        check(mix == shared && model.viewer.player.currentItem?.audioMix != nil,
              "invariant I2: the viewer plays one composition with the gains of the shared meter")
        // This run's export measured on its own, reading the files in other pieces.
        let writtenWith = await export.meter.mix(for: composed.sound)
        let apart = mix.apart(from: writtenWith)
        print(String(format: "smoke:        gains of the viewer and of a second measurement differ by %.5f dB at most", apart))
        check(writtenWith.complete && apart < 0.01,
              "invariant I2: the export wrote with the same gains")
        try await shot("invariant-I2-levels-one-composition")
        for (number, scene) in writtenWith.scenes.enumerated() {
            print(String(format: "smoke:        scene %d: %.2f LUFS, %.2f dBTP, gain %+.2f dB%@", number + 1,
                         scene.loudness ?? -.infinity, scene.peak, scene.gain, scene.held ? ", held by a limit" : ""))
        }
    }

    private func pickSecondClip() async throws {
        guard let block = model.areas["clip-2"] else { throw Failure("the second clip is not on the timeline") }
        try await click(CGPoint(x: block.midX, y: block.midY))
        // The click takes its way through the event queue, later than its pause on a busy Mac.
        try await wait("the click to select the second clip (app in front: \(NSApp.isActive))", seconds: 20) {
            model.selectedSegment == 2
        }
        try await filmShown()
    }

    private func filmShown() async throws {
        try await pause(150)
        try await wait("the film in the viewer", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
    }

    private func measured() async throws {
        try await wait("the levels", seconds: 60) { model.viewer.state == .ready && model.viewer.measuring == nil }
    }

    private func press(_ area: String) async throws {
        guard let frame = model.areas[area] else { throw Failure("\(area) is not on screen") }
        try await click(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// A click into a field, all of it selected, the text typed and Return.
    private func type(_ text: String, into field: String) async throws {
        try await press("field-\(field)")
        try await wait("the field \(field)") { window?.firstResponder is NSTextView }
        // Not through the menu: it does not take Command-A while another app is in front.
        (window?.firstResponder as? NSTextView)?.selectAll(nil)
        let codes: [Character: UInt16] = ["0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26,
                                          "8": 28, "9": 25, "-": 27, ".": 47]
        for character in text { try await key(String(character), code: codes[character] ?? 0) }
        try await key("\r", code: 36)
        try await pause()
        try await filmShown()
    }
}
