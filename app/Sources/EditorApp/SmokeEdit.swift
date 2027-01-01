import AVFoundation
import AppKit
import Engine
import FilmDocuments
import TestClips

/// The editing part of the smoke run, on its own: `smoke.sh edit`. The mouse and the keys are
/// events sent to the window, so each operation takes the way it takes for a person. After
/// each one the film is compared with the same edit of the engine.
/// The times of the events the run sent, by which they are told from a person's.
@MainActor private var sent: Set<TimeInterval> = []

extension Smoke.Run {
    // MARK: - Mouse and keys

    /// Whoever is at work on the Mac moves the mouse and types into the window that has just
    /// come to the front: such a key or drag changes the film the run compares. The window is
    /// given only the run's own events, and the log says when another one was set aside.
    /// Keys typed into a text field get past this.
    func ignoreOthers() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                                    .rightMouseDown, .rightMouseUp, .keyDown, .scrollWheel]) { event in
            let time = event.timestamp
            let away = MainActor.assumeIsolated { sent.map { Swift.abs($0 - time) }.min() ?? .infinity }
            // A little apart is allowed, in case a time comes back rounded.
            if away < 0.0005 { return event }
            print("smoke:        set aside an event from outside the run, type \(event.type.rawValue), "
                + "\(String(format: "%.6f", away)) s from the run's nearest")
            return nil
        }
    }

    private func post(_ event: NSEvent) {
        sent.insert(event.timestamp)
        NSApp.postEvent(event, atStart: false)
    }

    private var ids: [SegmentID] { model.film?.segments.map(\.id) ?? [] }

    func pause(_ milliseconds: Int = 250) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Nothing is sent before the app is active and the window, or its sheet, takes the keys:
    /// behind another app a drag or a shortcut of the menu can be lost. A screen that is locked,
    /// or someone at work on the Mac who keeps the front, ends the run with that reason.
    private func front() async throws {
        guard let window else { return }
        try await wait("the window to be in front") {
            if NSApp.isActive && (window.isKeyWindow || window.attachedSheet?.isKeyWindow == true) { return true }
            NSApp.activate(ignoringOtherApps: true)
            (window.attachedSheet ?? window).makeKeyAndOrderFront(nil)
            return false
        }
    }

    /// Where a SwiftUI point of the window is for AppKit's events.
    private func inWindow(_ point: CGPoint) -> NSPoint {
        guard let view = window?.contentView else { return .zero }
        return view.convert(NSPoint(x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y), to: nil)
    }

    private func mouse(_ type: NSEvent.EventType, _ point: CGPoint) async throws {
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: inWindow(point), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1) else { throw Failure("no mouse event") }
        post(event)
        try await pause(30)
    }

    func click(_ point: CGPoint) async throws {
        try await front()
        try await mouse(.leftMouseDown, point)
        try await mouse(.leftMouseUp, point)
        try await pause()
    }

    /// Takes hold at `from` and goes to `to`; `held` runs before the mouse is let go.
    private func drag(_ from: CGPoint, to: CGPoint, held: (() async throws -> Void)? = nil) async throws {
        try await front()
        try await mouse(.leftMouseDown, from)
        for step in 1...8 {
            let part = Double(step) / 8
            try await mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * part,
                                                       y: from.y + (to.y - from.y) * part))
        }
        try await pause()
        try await held?()
        try await mouse(.leftMouseUp, to)
        try await pause()
    }

    func key(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        // A sheet or a field has its own window state; the first responder stays as it is.
        try await front()
        var made = window.flatMap { window in
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
        }
        // The menu takes the Delete key only from an event made as the keyboard makes it.
        // Such an event has no window, which the guard of a text field needs.
        if code == 51, !(window?.firstResponder is NSTextView) {
            made = CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true).flatMap { NSEvent(cgEvent: $0) }
        }
        guard let event = made else { throw Failure("no key event") }
        post(event)
        try await pause()
    }

    /// A shortcut as the keyboard makes it: where a sign lies depends on its layout. The
    /// event goes to the menu, as from a key.
    func shortcut(_ signs: Set<String>, _ flags: CGEventFlags) async throws {
        try await front()
        let events = (CGKeyCode(0)..<60).lazy.compactMap { code -> NSEvent? in
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) else { return nil }
            key.flags = flags
            // The codes of the modifier keys make other events, which have no characters: asking
            // them raises an exception, and one inside a task ends the app later.
            return NSEvent(cgEvent: key).flatMap { $0.type == .keyDown ? $0 : nil }
        }
        let taken = events.contains {
            signs.contains($0.charactersIgnoringModifiers?.lowercased() ?? "") && NSApp.mainMenu?.performKeyEquivalent(with: $0) == true
        }
        if !taken { throw Failure("no menu item takes Command with \(signs.sorted())") }
        try await pause()
    }

    private func press(_ name: String) async throws {
        switch name {
        case "redo": return try await shortcut(["z"], [.maskCommand, .maskShift])
        case "zoom in": return try await shortcut(["+", "="], .maskCommand)
        case "zoom out": return try await shortcut(["-"], .maskCommand)
        case "fit": return try await shortcut(["0"], .maskCommand)
        default: break
        }
        let keys: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
            "s": ("s", 1, []), "i": ("i", 34, []), "o": ("o", 31, []), "n": ("n", 45, []), "e": ("e", 14, []),
            "space": (" ", 49, []), "delete": ("\u{7F}", 51, []), "return": ("\r", 36, []),
            "undo": ("z", 6, .command),
            "earlier": ("\u{F702}", 123, [.command, .option, .numericPad, .function]),
            "later": ("\u{F703}", 124, [.command, .option, .numericPad, .function]),
        ]
        guard let (characters, code, modifiers) = keys[name] else { throw Failure("no key \(name)") }
        try await key(characters, code: code, modifiers)
    }

    // MARK: - Places on the timeline

    /// The x of a film frame, and the height of the clips.
    private func place(_ frame: Double) throws -> CGPoint {
        guard let ruler = model.areas["ruler"] else { throw Failure("the ruler is not on screen") }
        return CGPoint(x: ruler.minX + frame * model.framePoints, y: ruler.maxY + Theme.space / 2 + 24)
    }

    /// A click on the ruler, in the middle of the frame's stretch.
    private mutating func playhead(to frame: Int) async throws {
        guard let ruler = model.areas["ruler"] else { throw Failure("the ruler is not on screen") }
        try await click(CGPoint(x: ruler.minX + (Double(frame) + 0.5) * model.framePoints, y: ruler.midY))
        try await ready()
        check(model.playhead == frame, "ruler: a click puts the playhead on frame \(model.playhead), wanted \(frame)")
    }

    private func ready() async throws {
        try await pause(50)
        try await wait("the viewer", seconds: 30) { model.viewer.state != .opening && !model.viewer.seeking }
    }

    // MARK: - The checks

    /// The window's film is the engine's after the same edits, and the viewer plays it.
    private mutating func agree(_ before: Film?, _ edits: [FilmEdit], _ step: String, undo name: String) async throws {
        var expected = before
        for edit in edits { try expected?.apply(edit) }
        try await ready()
        check(model.film == expected && model.film != before,
              "\(step): the window's film is the engine's \(model.film?.segments.map { "\($0.id):\($0.start)+\($0.count)" } ?? [])")
        check(model.document?.undoManager?.undoActionName == name && model.undoTitle == "Undo \(name)",
              "\(step): one step named \(model.undoTitle)")
        if let film = model.film, model.viewer.film != nil {
            check(model.viewer.film == film && model.viewer.composed?.duration == film.rate.time(ofFrame: film.frameCount),
                  "\(step): the viewer plays the film, \(film.frameCount) frames, on frame \(model.playhead)")
        }
    }

    /// The picture on the viewer's frame is the one the film has there, by its colour.
    private mutating func checkPicture(_ step: String) async throws {
        try await ready()
        guard let film = model.film, let item = model.viewer.player.currentItem,
              let placed = film.placement(at: model.playhead) else { return check(false, "\(step): no picture") }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        defer { item.remove(output) }
        var buffer: CVPixelBuffer?
        try await wait("the picture") {
            buffer = output.copyPixelBuffer(forItemTime: model.viewer.player.currentTime(), itemTimeForDisplay: nil) ?? buffer
            return buffer != nil
        }
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            + CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
            + CVPixelBufferGetWidth(buffer) / 2 * 4
        let seen = SIMD3(Int(p[2]), Int(p[1]), Int(p[0]))
        let source = placed.segment.start + model.playhead - placed.start
        let wanted = TestClips.colour(source)
        check(abs(seen.x - wanted.x) <= 8 && abs(seen.y - wanted.y) <= 8 && abs(seen.z - wanted.z) <= 8,
              "\(step): the picture is frame \(source) of \(placed.segment.clip.name) (\(seen), wanted \(wanted))")
    }

    private func add(_ name: String) async throws {
        model.selection = model.entries.first { $0.name == name }?.url
        try await wait("\(name) in the viewer") { model.viewer.state == .ready }
        // The button with the shortcut E appears with the next drawing of the window.
        try await pause()
        try await press("e")
    }

    private func offsetField(_ view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.placeholderString == "Offset in s" { return field }
        return view.subviews.lazy.compactMap { offsetField($0) }.first
    }

    // MARK: - The run

    mutating func editing(work: URL) async throws {
        let recentBefore = NSDocumentController.shared.recentDocumentURLs
        defer {
            NSDocumentController.shared.clearRecentDocuments(nil)
            recentBefore.reversed().forEach(NSDocumentController.shared.noteNewRecentDocumentURL)
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        ignoreOthers()
        window?.isRestorable = false
        let clips = work.appendingPathComponent("clips"), sound = work.appendingPathComponent("sound")
        let film = work.appendingPathComponent("out/cut.videoedit")
        model.viewer.player.isMuted = true
        try await wait("the document") { model.document != nil }
        model.open(clips)
        try await wait("the folder") { if case .read = model.folder { true } else { false } }

        // Adding, by the key E.
        try await add("a.mov")
        try await add("c.mp4")
        try await add("a.mov")
        try await pause()
        check(ids == [1, 2, 3] && model.film?.frameCount == 288 && model.undoTitle == "Undo Add Clip",
              "add: three clips \(ids), \(model.film?.frameCount ?? 0) frames, \(model.undoTitle)")
        guard let added = model.film else { return }
        var history = [added]

        // A click selects and shows the film.
        try await click(place(144))
        try await ready()
        check(model.selectedSegment == 2 && model.viewer.film == model.film && model.selection == nil,
              "a click on the second clip selects it and shows the film")
        try await shot("walkthrough-41-selected")

        // Trim the end of the first clip, snapping off and on.
        try await playhead(to: 60)
        try await press("n")
        check(!model.snapping, "N turns snapping off")
        var before = model.film
        try await drag(place(120 - 0.5), to: place(61 - 0.5))
        try await agree(before, [.trim(1, start: 0, count: 61)], "drag the end, snapping off", undo: "Trim")
        try await press("undo")
        try await ready()
        check(model.film == before, "Command Z takes the trim back")
        try await press("n")
        check(model.snapping, "N turns snapping on")
        try await playhead(to: 60)
        let composed = model.viewer.composed?.composition
        var during = false
        try await drag(place(120 - 0.5), to: place(61 - 0.5)) { [self] in
            during = model.drag?.trim?.count == 60 && model.viewer.composed?.composition === composed
                && model.film == before
            try await shot("walkthrough-42-trim-dragging")
        }
        check(during, "while dragging: the clip snaps to the playhead at 60, nothing is rebuilt")
        try await agree(before, [.trim(1, start: 0, count: 60)], "drag the end, snapping on", undo: "Trim")
        history.append(model.film!)

        // Trim the start of the second clip: it is on frames 60 to 108.
        before = model.film
        try await playhead(to: 200)
        try await drag(place(60 + 0.5), to: place(72 + 0.5))
        try await agree(before, [.trim(2, start: 12, count: 36)], "drag the start", undo: "Trim")
        check(model.playhead == 188, "drag the start: the playhead stays on its picture, frame \(model.playhead)")
        try await checkPicture("drag the start")
        history.append(model.film!)

        // Move the third clip to the front.
        before = model.film
        var target: SegmentID?
        try await drag(place(160), to: place(10)) { [self] in
            target = model.drag?.before
            try await shot("walkthrough-43-moving")
        }
        check(target == 1, "while moving: the clip will go before the first")
        try await agree(before, [.move(3, before: 1)], "drag a clip", undo: "Move Clip")
        check(ids == [3, 1, 2], "drag a clip: the order is \(ids)")
        try await checkPicture("drag a clip")
        history.append(model.film!)

        // Move by the menu's keys.
        before = model.film
        try await click(place(60))
        try await press("later")
        try await agree(before, [.move(3, before: 2)], "Option Command right", undo: "Move Clip")
        history.append(model.film!)
        before = model.film
        try await press("earlier")
        try await agree(before, [.move(3, before: 1)], "Option Command left", undo: "Move Clip")
        history.append(model.film!)

        // Split at the playhead.
        try await playhead(to: 50)
        before = model.film
        try await press("s")
        try await agree(before, [.split(3, at: 50)], "S splits", undo: "Split Clip")
        check(model.playhead == 50, "split: the playhead stays on frame \(model.playhead)")
        try await checkPicture("split")
        try await shot("walkthrough-44-split")
        history.append(model.film!)

        // Refused: the playhead is where a clip starts.
        before = model.film
        try await press("s")
        check(model.film == before && model.timelineNotice == "Move the playhead inside a clip to split it.",
              "S at the start of a clip is refused: \(model.timelineNotice ?? "no notice")")
        try await shot("walkthrough-45-refused")

        // I and O trim the selected clip to the playhead.
        try await click(place(25))
        try await playhead(to: 10)
        before = model.film
        try await press("i")
        try await agree(before, [.trim(3, start: 10, count: 40)], "I", undo: "Trim")
        history.append(model.film!)
        try await playhead(to: 30)
        before = model.film
        try await press("o")
        try await agree(before, [.trim(3, start: 10, count: 30)], "O", undo: "Trim")
        history.append(model.film!)

        // Delete the selected clip and close the gap.
        before = model.film
        let second = ids[1]
        try await click(place(40))
        check(model.selectedSegment == second, "the second clip is selected")
        try await press("delete")
        try await agree(before, [.delete(second)], "Delete", undo: "Delete Clip")
        check(model.selectedSegment == nil, "delete: nothing is selected")
        history.append(model.film!)
        try await shot("walkthrough-46-deleted")

        // Every step back and forth. The history holds the film after each step.
        var end = model.film!
        for index in history.indices.dropLast().reversed() {
            try await press("undo")
            check(model.film == history[index], "undo \(history.count - 1 - index): \(model.undoTitle) is next")
        }
        try await ready()
        check(model.film == added && model.redoTitle == "Redo Trim", "all edits undone: \(model.redoTitle)")
        let edit = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
        // What opening the menu does.
        if let edit { edit.delegate?.menuNeedsUpdate?(edit) }
        try await pause(500)
        let titles = edit?.items.map(\.title) ?? []
        check(titles.contains("Undo Add Clip") && titles.contains("Redo Trim"), "Edit menu: \(titles.prefix(3))")
        for index in history.indices.dropFirst() {
            try await press("redo")
            check(model.film == history[index], "redo \(index): the film is as after that step")
        }
        try await ready()
        check(model.film == end, "all redone")

        // Saved, closed and opened again: the same film with the same ids. Two clips more
        // first, so that the film is long enough to zoom into.
        try await add("a.mov")
        try await add("a.mov")
        try await ready()
        check(model.film?.segments.count == end.segments.count + 2, "two clips more: ids \(ids)")
        end = model.film!
        try await model.document?.save(to: film, ofType: FilmDocument.type, for: .saveAsOperation)
        model.newFilm()
        try await wait("a new film") { model.film == nil }
        check(model.undoTitle == "Undo", "a new film has nothing to undo")
        model.openFilm(film)
        try await wait("the film") { model.film != nil }
        try await wait("the search") { model.missing.isEmpty }
        check(model.film == end && model.document?.isDocumentEdited == false,
              "saved and opened: the same film, ids \(ids)")

        // Zoom, and scroll to the playhead.
        let fit = model.framePoints
        try await press("zoom in")
        try await press("zoom in")
        check(model.framePoints > fit * 2 && model.framePoints <= 12, "Command + zooms to \(model.framePoints) points a frame")
        try await pause(400)
        let ruler = model.areas["ruler"]!
        check(ruler.width > (model.areas["timeline"]?.width ?? 0) * 1.5, "zoomed: the timeline is \(Int(ruler.width)) wide and scrolls")
        before = model.film
        let last = ids.count - 1
        let placed = model.film!.placements[last]
        model.movePlayhead(to: placed.start + 5)
        try await ready()
        try await pause(600)
        let head = model.areas["ruler"]!.minX + Double(model.playhead) * model.framePoints
        check(head > 0 && head < (model.areas["timeline"]?.maxX ?? 0), "zoomed: the playhead is scrolled into view")
        try await drag(place(Double(placed.start) + 0.5), to: place(Double(placed.start) + 8.5))
        try await agree(before, [.trim(placed.segment.id, start: placed.segment.start + 8,
                                       count: placed.segment.count - 8)], "drag while zoomed", undo: "Trim")
        try await shot("walkthrough-47-zoomed")
        try await press("undo")
        check(model.film == end && model.document?.isDocumentEdited == false, "undone to what is saved: no unsaved mark")
        try await press("fit")
        check(model.zoom == nil, "Command 0 shows the whole film")
        try await pause(400)

        // Playing goes on after an edit.
        try await playhead(to: 2)
        try await press("space")
        try await wait("playing") { model.playhead >= 8 }
        before = model.film
        try await press("s")
        try await ready()
        try await wait("playing after the split") { model.viewer.playing }
        let at = model.playhead
        try await wait("moving on") { model.playhead > at + 3 }
        check(model.film?.segments.count == (before?.segments.count ?? 0) + 1,
              "split while playing: it plays on, from frame \(at) to \(model.playhead)")
        try await shot("walkthrough-48-playing-on")
        try await press("space")
        try await press("undo")
        try await ready()

        // While a text field is typed into, the keys are its own.
        model.open(sound)
        try await wait("the sound folder", seconds: 60) { model.matching == .done }
        try await pause(500)
        var found = false
        for entry in model.entries where entry.clip != nil && !found {
            guard model.sounds.used(for: entry.url) != nil else { continue }
            found = true
            model.selection = entry.url
        }
        try await wait("a clip with a recording") { model.viewer.state == .ready && offsetField(window?.contentView) != nil }
        guard found, let field = offsetField(window?.contentView) else { return check(false, "the offset field is there") }
        model.selectedSegment = ids.first
        before = model.film
        window?.makeFirstResponder(field)
        try await pause()
        for name in ["s", "i", "o", "n", "e", "space", "delete", "delete"] { try await press(name) }
        let typed = (window?.firstResponder as? NSTextView)?.string ?? ""
        check(typed == "sion" && model.film == before && model.snapping && !model.viewer.playing,
              "in the offset field the keys type: \"\(typed)\", the film is untouched")
        try await shot("walkthrough-49-typing")

        // A sound setting is a step too, and matching stays through it.
        (window?.firstResponder as? NSTextView)?.selectAll(nil)
        (window?.firstResponder as? NSTextView)?.insertText("0.25", replacementRange: NSRange(location: 0, length: typed.count))
        try await pause()
        let matched = model.sounds
        try await press("return")
        window?.makeFirstResponder(nil)
        try await pause()
        check(model.undoTitle == "Undo Set Offset" && model.sounds != matched, "Set Offset is a step: \(model.undoTitle)")
        try await press("undo")
        check(model.sounds == matched && model.film?.segments == before?.segments,
              "undone: the sound is as matched, the clips as before")

        // Every clip deleted, and back.
        model.selection = nil
        for _ in ids {
            guard let first = model.film?.placements.first else { break }
            try await click(place(Double(first.segment.count) / 2))
            try await press("delete")
        }
        try await pause()
        check(model.film?.segments.isEmpty == true && model.viewer.film == nil, "every clip deleted: an empty timeline")
        try await shot("walkthrough-50-all-deleted")
        for _ in end.segments { try await press("undo") }
        try await ready()
        check(model.film?.segments == end.segments && model.viewer.film == model.film,
              "and back with Command Z, in the viewer too: \(ids)")
        try await shot("walkthrough-51-back")
    }
}
