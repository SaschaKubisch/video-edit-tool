import AVFoundation
import AppKit
import Engine

/// The smoke run: with VE_SMOKE set, the app walks through its states, checks each one,
/// takes screenshots and quits. Paths come by environment, not by argument: AppKit treats a
/// file argument as "open this document" and then opens no window.
@MainActor
enum Smoke {
    static func runIfAsked(_ model: AppModel) async {
        let environment = ProcessInfo.processInfo.environment
        guard let mode = environment["VE_SMOKE"] else { return }
        // Never outlive a hang.
        // A line at a time, so that a run that dies has said how far it came.
        setvbuf(stdout, nil, _IOLBF, 0)
        let patience = environment["VE_TIMEOUT"].flatMap(Int.init) ?? 120
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(patience)) {
            print("smoke: FAILED, no result after \(patience) s")
            fflush(stdout)
            // Not to leave an unsaved film behind, if the app can still answer.
            DispatchQueue.main.async { model.discardDraft() }
            Thread.sleep(forTimeInterval: 2)
            exit(1)
        }
        var run = Run(model: model, shots: environment["VE_SHOTS"].map { URL(fileURLWithPath: $0) })
        do {
            guard let folder = environment["VE_FOLDER"] else { throw Failure("VE_FOLDER is not set") }
            try await run.prepareWindow()
            switch mode {
            case "states":
                guard let empty = environment["VE_EMPTY"] else { throw Failure("VE_EMPTY is not set") }
                try await run.states(clips: URL(fileURLWithPath: folder), empty: URL(fileURLWithPath: empty))
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.exportStates(clips: URL(fileURLWithPath: folder), out: URL(fileURLWithPath: out))
                try await run.stuckStates(out: URL(fileURLWithPath: out))
                try await run.soundStates(folder: URL(fileURLWithPath: folder).deletingLastPathComponent()
                    .appendingPathComponent("sound"), out: URL(fileURLWithPath: out))
            case "open":
                try await run.open(folder: URL(fileURLWithPath: folder), limit: environment["VE_LIMIT"].flatMap(Int.init))
            case "export":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.exportReal(folder: URL(fileURLWithPath: folder),
                                         limit: environment["VE_LIMIT"].flatMap(Int.init), out: URL(fileURLWithPath: out))
            case "match":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.matchReal(folder: URL(fileURLWithPath: folder),
                                        limit: environment["VE_LIMIT"].flatMap(Int.init), out: URL(fileURLWithPath: out))
            case "relink":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.relinking(work: URL(fileURLWithPath: out).deletingLastPathComponent())
            case "edit":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.editing(work: URL(fileURLWithPath: out).deletingLastPathComponent())
            case "colour":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.colourReal(folder: URL(fileURLWithPath: folder), out: URL(fileURLWithPath: out))
            case "levels":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.levels(folder: URL(fileURLWithPath: folder), out: URL(fileURLWithPath: out))
            case "loudness":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.loudnessReal(folder: URL(fileURLWithPath: folder),
                                           limit: environment["VE_LIMIT"].flatMap(Int.init), out: URL(fileURLWithPath: out))
            case "mixed":
                guard let out = environment["VE_OUT"] else { throw Failure("VE_OUT is not set") }
                try await run.mixed(folder: URL(fileURLWithPath: folder), out: URL(fileURLWithPath: out))
            case "mixedreal":
                guard let out = environment["VE_OUT"], let other = environment["VE_OTHER"],
                      let screen = environment["VE_SCREEN"] else { throw Failure("VE_OUT, VE_OTHER or VE_SCREEN is not set") }
                try await run.mixedReal(braw: URL(fileURLWithPath: folder), other: URL(fileURLWithPath: other),
                                        screen: URL(fileURLWithPath: screen), out: URL(fileURLWithPath: out))
            case "colours":
                try await run.colourStates(folder: URL(fileURLWithPath: folder))
            case "crash":
                try await run.crash(clips: URL(fileURLWithPath: folder))
            case "restored":
                try await run.restored()
            case "switching":
                try await run.switching(clips: URL(fileURLWithPath: folder),
                                        changes: environment["VE_CHANGES"].flatMap(Int.init) ?? 500)
            case "playback":
                try await run.playback(folder: URL(fileURLWithPath: folder))
            default:
                throw Failure("unknown VE_SMOKE mode \(mode)")
            }
        } catch {
            run.failures.append(describe(error))
        }
        // No run leaves a film in the recent list or an autosaved one behind.
        model.discardDraft()
        for failure in run.failures { print("smoke: FAILED: \(failure)") }
        fflush(stdout)
        exit(run.failures.isEmpty ? 0 : 1)
    }

    @MainActor
    struct Run {
        let model: AppModel
        let shots: URL?
        var failures: [String] = []
        var window: NSWindow?

        mutating func check(_ ok: Bool, _ what: String) {
            print("smoke: \(ok ? "ok    " : "FAILED") \(what)")
            if !ok { failures.append(what) }
        }

        func wait(_ what: String, seconds: Double = 20, until done: () -> Bool) async throws {
            let clock = ContinuousClock()
            let end = clock.now + .seconds(seconds)
            while !done() {
                if clock.now > end { throw Failure("timed out waiting for \(what)") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        mutating func prepareWindow() async throws {
            try await wait("the window") { NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) } }
            let window = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) }!
            window.setFrame(NSRect(x: 40, y: 40, width: 1280, height: 800), display: true)
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            self.window = window
        }

        func shot(_ name: String) async throws {
            guard let shots, let window else { return }
            try await Task.sleep(for: .milliseconds(700))
            let file = shots.appendingPathComponent("\(name)-1280x800.png")
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", file.path]
            try capture.run()
            capture.waitUntilExit()
            guard capture.terminationStatus == 0, FileManager.default.fileExists(atPath: file.path) else {
                throw Failure("screencapture failed for \(name)")
            }
        }

        private func isRead() -> Bool { if case .read = model.folder { true } else { false } }

        mutating func checkLayout(chat: Bool) {
            let a = model.areas
            guard let list = a["list"], let viewer = a["viewer"], let timeline = a["timeline"] else {
                return check(false, "layout: list, viewer and timeline are on screen")
            }
            let right = chat ? a["chat"] : nil
            check(list.maxX <= viewer.minX + 1, "layout: clip list left of the viewer")
            check(timeline.minY >= max(list.maxY, viewer.maxY) - 1, "layout: timeline below")
            check(abs(timeline.minX - list.minX) < 1 && abs(timeline.maxX - (right ?? viewer).maxX) < 1,
                  "layout: timeline across the whole width")
            if chat {
                check(right.map { $0.minX >= viewer.maxX - 1 } == true, "layout: chat right of the viewer")
            } else {
                check(a["chat"] == nil && viewer.width > 900, "layout: chat hidden, viewer takes its width")
            }
        }

        /// Chooses a clip, plays it for a moment and seeks to `target`. Both are checked
        /// on the pictures the player delivers. Returns the centre pixel at `target`.
        mutating func play(_ entry: ClipEntry, seconds: Double, target: Int, shots names: (String, String)? = nil)
            async throws -> SIMD3<Int>?
        {
            let viewer = model.viewer
            viewer.player.isMuted = true
            let start = ContinuousClock.now
            model.selection = entry.url
            try await wait("\(entry.name) in the viewer") { viewer.state != .opening }
            guard viewer.state == .ready, let item = viewer.player.currentItem else {
                check(false, "\(entry.name): opens in the viewer (\(viewer.state)) \(viewer.failureDetail ?? "no detail")")
                return nil
            }
            let opened = (ContinuousClock.now - start) / .milliseconds(1)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            item.add(output)

            viewer.togglePlay()
            // The start and the speed are told apart: a clip on a drive takes a moment to move.
            let pressed = ContinuousClock.now
            try await wait("\(entry.name) to start playing") { viewer.player.currentTime().seconds > 0 }
            let started = (ContinuousClock.now - pressed) / .milliseconds(1)
            let from = viewer.player.currentTime().seconds
            var pictures = 0
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                let time = output.itemTime(forHostTime: CACurrentMediaTime())
                if output.hasNewPixelBuffer(forItemTime: time),
                   output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil { pictures += 1 }
                try await Task.sleep(for: .milliseconds(5))
            }
            let advanced = viewer.player.currentTime().seconds - from
            if let name = names?.0 { try await shot(name) }
            viewer.togglePlay()
            check(advanced > seconds * 0.7 && pictures > 5,
                  "\(entry.name): plays, moving after \(Int(started)) ms, then \(String(format: "%.2f", advanced)) s and \(pictures) pictures in \(seconds) s, opened in \(Int(opened)) ms")

            viewer.seek(toFrame: target)
            try await wait("the seek") { !viewer.seeking }
            var buffer: CVPixelBuffer?
            var shown = CMTime.invalid
            try await wait("the picture after the seek") {
                buffer = output.copyPixelBuffer(forItemTime: viewer.player.currentTime(), itemTimeForDisplay: &shown)
                    ?? buffer
                return buffer != nil && viewer.rate.frame(at: shown) == target
            }
            try await Task.sleep(for: .milliseconds(100))
            check(viewer.frame == target && viewer.rate.frame(at: viewer.player.currentTime()) == target,
                  "\(entry.name): scrubbed to frame \(target), the viewer is on frame \(viewer.frame)")
            if let name = names?.1 { try await shot(name) }
            return buffer.map(centre)
        }

        private func centre(_ buffer: CVPixelBuffer) -> SIMD3<Int> {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
                + CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
                + CVPixelBufferGetWidth(buffer) / 2 * 4
            return SIMD3(Int(p[2]), Int(p[1]), Int(p[0]))
        }

        /// Real clips: reads the folder, with `limit` files spread over it, then plays and
        /// scrubs each `.braw` clip that was read. No screenshots: the pictures are private.
        mutating func open(folder: URL, limit: Int?) async throws {
            model.limit = limit
            let start = ContinuousClock.now
            model.open(folder)
            try await wait("the folder", seconds: 240) {
                if case .failed = model.folder { true } else { isRead() }
            }
            guard isRead() else { return check(false, "the folder is read (\(model.folder))") }
            let took = (ContinuousClock.now - start) / .seconds(1)
            print("smoke:        \(model.entries.count) files read in \(String(format: "%.1f", took)) s")
            for entry in model.entries {
                if let clip = entry.clip {
                    print("smoke:        \(entry.name) \(clip.rate.timecode(ofFrame: clip.frameCount)) \(clip.width)x\(clip.height) \(framesPerSecond(clip.rate))")
                } else {
                    check(false, "\(entry.name) opens: \(entry.reason ?? "") \(entry.detail ?? "")")
                }
            }
            check(model.extensionProblem == nil, "no extension warning")
            let braw = model.entries.filter { $0.url.pathExtension.lowercased() == "braw" && $0.clip != nil }
            check(!braw.isEmpty, "\(braw.count) .braw clips to play")
            for entry in braw.prefix(8) {
                let first = entry == braw.first
                _ = try await play(entry, seconds: 2, target: entry.clip!.frameCount / 2,
                                   shots: first ? ("real-playing", "real-scrubbed") : nil)
            }
        }

        mutating func states(clips: URL, empty: URL) async throws {
            try await Task.sleep(for: .milliseconds(500))
            check(model.folder == .none && model.entries.isEmpty, "start: no folder, no clips")
            checkLayout(chat: true)
            try await shot("walkthrough-01-start")

            model.open(clips.appendingPathComponent("missing"))
            try await wait("the folder error") { if case .failed = model.folder { true } else { false } }
            check(true, "a folder that cannot be read shows its reason")
            try await shot("walkthrough-02-folder-error")

            model.open(empty)
            try await wait("the empty folder", until: isRead)
            check(model.entries.isEmpty, "empty folder: no rows")
            try await shot("walkthrough-03-empty-folder")

            // Hold the reading after the first row, so that the loading state can be looked at.
            final class Hold { var held = false; var release = false }
            let hold = Hold()
            model.afterFirstEntry = {
                hold.held = true
                while !hold.release { try? await Task.sleep(for: .milliseconds(20)) }
            }
            model.open(clips)
            try await wait("the first row") { hold.held }
            check(model.entries.count == 1, "reading: the first row is there before the rest")
            try await shot("walkthrough-04-reading")
            hold.release = true
            model.afterFirstEntry = nil
            try await wait("the folder", until: isRead)

            let names = model.entries.map(\.name)
            check(names == ["a.mov", "b.mov", "c.mp4", "damaged.braw", "damaged.mov"], "list: \(names)")
            for entry in model.entries {
                if let clip = entry.clip {
                    print("smoke:        \(entry.name) \(clip.frameCount) frames \(clip.width)x\(clip.height) \(framesPerSecond(clip.rate))")
                } else {
                    print("smoke:        \(entry.name) cannot be opened: \(entry.reason ?? "")")
                }
            }
            check(model.entries.filter { $0.clip == nil }.map(\.name) == ["damaged.braw", "damaged.mov"],
                  "list: the two damaged files are named with a reason")
            check(model.extensionProblem == nil, "one damaged .braw does not raise the extension warning")
            try await shot("walkthrough-05-clips")

            let a = model.entries.first { $0.name == "a.mov" }!
            final class Gate { var reached = false; var release = false }
            let gate = Gate()
            model.viewer.beforeOpening = {
                gate.reached = true
                while !gate.release { try? await Task.sleep(for: .milliseconds(20)) }
            }
            model.selection = a.url
            try await wait("the clip to start opening") { gate.reached }
            check(model.viewer.state == .opening, "opening: the viewer says so")
            try await shot("walkthrough-06-opening")
            gate.release = true
            model.viewer.beforeOpening = nil
            model.selection = nil
            let colour = try await play(a, seconds: 1.5, target: 77,
                                        shots: ("walkthrough-07-playing", "walkthrough-08-scrubbed"))
            // Frame 77 of the generated clip has this colour (TestClips.colour).
            let expected = SIMD3(30 + 4 * (77 % 50), 64, 128)
            check(colour.map { abs($0 &- expected).max() <= 8 } == true,
                  "a.mov: the picture is that of frame 77 (\(colour.map { "\($0)" } ?? "none"), expected \(expected))")

            model.selection = model.entries.first { $0.name == "damaged.braw" }?.url
            try await shot("walkthrough-09-unreadable-clip")

            model.selection = nil
            let gone = clips.appendingPathComponent("gone.mov")
            model.viewer.show(Clip(url: gone, frameCount: 24, rate: FrameRate(24, 1), width: 640, height: 360,
                                   hasAudio: false))
            try await wait("the clip to fail") { model.viewer.state != .opening }
            if case .failed(let reason) = model.viewer.state {
                check(true, "a clip that cannot be played shows why: \(reason) \(model.viewer.failureDetail ?? "no detail")")
            } else {
                check(false, "a clip that cannot be played shows why")
            }
            try await shot("walkthrough-10-clip-cannot-play")
            model.viewer.show(nil)
            model.chatVisible = false
            try await wait("the chat to go") { model.areas["chat"] == nil }
            try await Task.sleep(for: .milliseconds(300))
            checkLayout(chat: false)
            try await shot("walkthrough-11-chat-hidden")
            model.chatVisible = true

            // Forced, for the screenshot: this Mac has the extension turned on.
            model.extensionProblem = .turnedOff
            try await shot("walkthrough-12-extension-off")
            model.extensionProblem = .missing
            try await shot("walkthrough-13-extension-missing")
            model.extensionProblem = nil

            model.open(clips.appendingPathComponent("a.mov"))
            check(model.notice != nil && model.entries.count == 5, "a dropped file is refused and the list stays")
            try await shot("walkthrough-14-file-dropped")

            try await timeline(clips: clips)
        }
    }
}

private func abs(_ v: SIMD3<Int>) -> SIMD3<Int> { SIMD3(Swift.abs(v.x), Swift.abs(v.y), Swift.abs(v.z)) }
