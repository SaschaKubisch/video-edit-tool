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
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
            print("smoke: FAILED, no result after 120 s")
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
            default:
                throw Failure("unknown VE_SMOKE mode \(mode)")
            }
        } catch {
            run.failures.append(describe(error))
        }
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

            model.selection = model.entries.first { $0.name == "damaged.braw" }?.url
            try await shot("walkthrough-08-unreadable-chosen")

            model.selection = nil
            model.chatVisible = false
            try await wait("the chat to go") { model.areas["chat"] == nil }
            try await Task.sleep(for: .milliseconds(300))
            checkLayout(chat: false)
            try await shot("walkthrough-09-chat-hidden")
            model.chatVisible = true

            // Forced, for the screenshot: this Mac has the extension turned on.
            model.extensionProblem = .turnedOff
            try await shot("walkthrough-10-extension-off")
            model.extensionProblem = nil
        }
    }
}
