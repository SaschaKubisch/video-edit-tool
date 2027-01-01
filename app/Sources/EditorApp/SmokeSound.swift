import AVFoundation
import AppKit
import Engine
import FilmDocuments

/// The sound part of the smoke run, on the generated clips with claps.
extension Smoke.Run {
    /// Waits for the matching of the open folder and returns the longest time the main
    /// thread did not come round meanwhile, in seconds.
    @discardableResult
    func waitForMatching(seconds: Double = 120) async throws -> Double {
        let clock = ContinuousClock()
        var last = clock.now
        var longest = Duration.zero
        try await wait("the matching", seconds: seconds) {
            longest = max(longest, clock.now - last)
            last = clock.now
            return model.matching == .done
        }
        return longest / .seconds(1)
    }

    /// The recordings the composition in the viewer takes its sound from.
    private func heard() -> Set<String> {
        let tracks = model.viewer.composed?.composition.tracks(withMediaType: .audio) ?? []
        return Set(tracks.flatMap(\.segments).compactMap { $0.sourceURL?.lastPathComponent })
    }

    private func clip(_ name: String) throws -> Clip {
        guard let clip = model.entries.first(where: { $0.name == name })?.clip else { throw Failure("no clip \(name)") }
        return clip
    }

    private func show(_ name: String) async throws {
        model.selection = try clip(name).url
        try await wait("\(name) in the viewer") { model.viewer.state == .ready }
    }

    mutating func soundStates(folder: URL, out: URL) async throws {
        model.selection = nil
        model.open(folder)
        try await wait("the sound folder", seconds: 60) { if case .read = model.folder { true } else { false } }
        check(model.matching != .none, "sound: matching starts when the folder is read (\(model.matching))")
        let stall = try await waitForMatching()
        print(String(format: "smoke:        longest stall of the main thread while matching: %.2f s", stall))

        let one = try clip("C001.mov"), two = try clip("C002.mov"), three = try clip("C003.mov"),
            four = try clip("C004.mov")
        func used(_ clip: Clip) -> String {
            guard let used = model.sounds.used(for: clip.url) else { return "camera sound" }
            return "\(used.recording.lastPathComponent) \(String(format: "%+.3f", used.offset))"
        }
        check(used(one) == "C001.WAV +0.500", "sound: the recording of the clip's own name: \(used(one))")
        check(used(two) == "ZOOM0002.WAV -0.400", "sound: the recording with a Zoom name: \(used(two))")
        check(model.sounds[three.url]?.recording != nil && model.sounds[three.url]?.offset == nil,
              "sound: a silent recording is a failed measurement: \(model.sounds[three.url]?.measured?.reason ?? "none")")
        check(model.sounds[four.url] != nil && model.sounds[four.url]?.recording == nil,
              "sound: a clip without a recording is named")

        try await show("C001.mov")
        check(heard() == ["C001.WAV"], "invariant I2: the viewer's composition takes its sound from \(heard())")
        let viewer = model.viewer
        viewer.player.isMuted = true
        viewer.togglePlay()
        try await wait("playing with the recording") { viewer.frame >= 36 }
        check(viewer.playing, "sound: the clip plays with the recording, frame \(viewer.frame)")
        viewer.togglePlay()
        try await shot("walkthrough-26-sound-matched")
        try await show("C003.mov")
        check(!heard().contains("ZOOM0003.WAV"), "sound: after a failed measurement the camera sound stays")
        try await shot("walkthrough-27-sound-failed")
        try await show("C004.mov")
        try await shot("walkthrough-28-sound-none")

        // A recording that does not hold the clip's sound waits for the user.
        let five = try clip("C005.mov")
        check(model.sounds[five.url]?.isUnconfirmed == true
              && model.sounds[five.url]?.recording?.lastPathComponent == "C005.WAV" && used(five) == "camera sound",
              "uncertain: the recording is named and not used (\(used(five)))")
        try await show("C005.mov")
        check(!heard().contains("C005.WAV"), "uncertain: the viewer plays the camera sound (\(heard()))")
        try await shot("walkthrough-39-sound-uncertain")
        model.confirmRecording(five)
        try await wait("the clip with its recording", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
        check(used(five).hasPrefix("C005.WAV ") && heard() == ["C005.WAV"],
              "confirmed: the viewer plays the recording (\(used(five)), \(heard()))")
        try await shot("walkthrough-40-sound-confirmed")
        let confirmed = used(five)

        // On the film: E still adds the clip, now that the pane has a text field.
        try await show("C001.mov")
        let frames = model.film?.frameCount ?? 0
        // E is the shortcut of "Add to Timeline", which appears with the next drawing of the
        // window after the viewer is ready. A key pressed before that goes nowhere.
        try await wait("the button with the shortcut E", seconds: 5) { hasButton(key: "e", in: window?.contentView) }
        press("e", code: 14)
        try await wait("the clip on the film", seconds: 5) { model.film?.frameCount == frames + one.frameCount }
        check(model.film?.sounds.used(for: one.url)?.recording.lastPathComponent == "C001.WAV",
              "sound: the film holds the clip's recording")
        model.movePlayhead(to: frames + 24)
        try await wait("the film in the viewer", seconds: 30) { viewer.state == .ready && !viewer.seeking }
        check(heard().contains("C001.WAV"), "invariant I2: the film plays the recording (\(heard()))")

        // By hand, while the film is in the viewer: it is built again.
        model.typeOffset("0,75", for: one)
        try await wait("the film again", seconds: 30) { viewer.state == .ready && !viewer.seeking }
        check(viewer.film?.sounds.used(for: one.url)?.offset == 0.75,
              "sound: a typed offset reaches the film in the viewer")
        model.typeOffset("soon", for: one)
        check(model.soundNotice != nil && model.sounds.used(for: one.url)?.offset == 0.75,
              "sound: text that is no number is refused: \(model.soundNotice ?? "no notice")")
        model.typeOffset("0.75", for: one)
        await model.chooseRecording(folder.appendingPathComponent("ZOOM0002.WAV"), for: four)
        check(model.sounds[four.url]?.hand?.recording.lastPathComponent == "ZOOM0002.WAV",
              "sound: another recording is chosen by hand (\(used(four)))")
        let chosen = used(four)
        try await show("C001.mov")
        try await shot("walkthrough-29-sound-corrected")

        model.open(folder)
        try await wait("the sound folder again", seconds: 60) { if case .read = model.folder { true } else { false } }
        try await waitForMatching()
        check(used(five) == confirmed, "confirmed: matched again, the confirmation stays (\(used(five)))")
        check(used(one) == "C001.WAV +0.750" && used(four) == chosen && used(two) == "ZOOM0002.WAV -0.400",
              "sound: matched again, what was set by hand stays: \(used(one)), \(used(two)), \(used(four))")
        try await show("C001.mov")
        try await shot("walkthrough-30-sound-matched-again")
        model.backToMatch(one)
        check(used(one) == "C001.WAV +0.500", "sound: back to the match: \(used(one))")
        try await savedSound(folder: folder, out: out)
    }

    /// The sound in the film's file: saved, opened again, and a recording that moved.
    private mutating func savedSound(folder: URL, out: URL) async throws {
        let film = out.appendingPathComponent("sound.videoedit")
        let one = try clip("C001.mov")
        let manager = FileManager.default
        defer { NSDocumentController.shared.clearRecentDocuments(nil) }
        try await model.document?.save(to: film, ofType: FilmDocument.type, for: .saveAsOperation)
        model.typeOffset("1.25", for: one)
        check(model.document?.isDocumentEdited == true, "saved sound: a change of the sound marks the film")
        try await model.document?.autosave(withImplicitCancellability: false)
        let text = try String(contentsOf: film, encoding: .utf8)
        check(text.contains("\"typed\" : 1.25"), "saved sound: autosave writes the typed offset into the file")

        let kept = model.sounds
        model.newFilm()
        try await wait("a new film") { model.film == nil }
        try await waitForMatching()
        model.openFilm(film)
        try await wait("the film") { model.film != nil }
        try await wait("the search") { model.missing.isEmpty }
        check(model.sounds == kept && model.matching == .none,
              "saved sound: opened again with the same sound, nothing is matched again")
        let playhead = (model.film?.frameCount ?? 0) - one.frameCount + 24
        model.movePlayhead(to: playhead)
        try await wait("the film in the viewer", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
        check(heard().contains("C001.WAV"), "saved sound: the opened film plays the recording (\(heard()))")
        try await shot("walkthrough-37-sound-saved")

        model.newFilm()
        try await wait("a new film") { model.film == nil }
        try await waitForMatching()
        let elsewhere = folder.deletingLastPathComponent().appendingPathComponent("moved-sound")
        try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let wav = folder.appendingPathComponent("C001.WAV"), moved = elsewhere.appendingPathComponent("C001.WAV")
        try manager.moveItem(at: wav, to: moved)
        defer { try? manager.moveItem(at: moved, to: wav) }
        model.openFilm(film)
        try await wait("the film") { model.film != nil }
        try await wait("the search") { model.missing.isEmpty }
        check(model.lostRecordings.map(\.name) == ["C001.WAV"], "moved recording: it is listed as missing")
        model.movePlayhead(to: playhead)
        try await Task.sleep(for: .milliseconds(300))
        check(model.viewer.film == nil, "moved recording: the film is not played with the camera sound instead")
        check(ExportModel(model: model).refused == "Find the missing recordings before exporting.",
              "moved recording: no export")
        try await shot("walkthrough-38-recording-missing")

        await model.findMissing(in: elsewhere)
        check(model.lostRecordings.isEmpty && model.document?.isDocumentEdited == true
              && model.sounds.used(for: one.url)?.recording.lastPathComponent == "C001.WAV",
              "moved recording: found in the chosen folder")
        model.movePlayhead(to: playhead)
        try await wait("the film in the viewer", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
        check(heard().contains("C001.WAV"), "moved recording: the film plays it from there")
        try await model.document?.autosave(withImplicitCancellability: false)
    }

    private func hasButton(key: String, in view: NSView?) -> Bool {
        guard let view else { return false }
        if let button = view as? NSButton { return button.keyEquivalent == key }
        return view.subviews.contains { hasButton(key: key, in: $0) }
    }

    private func press(_ key: String, code: UInt16) {
        guard let window else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: key,
                                            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) {
                NSApp.sendEvent(event)
            }
        }
    }
}
