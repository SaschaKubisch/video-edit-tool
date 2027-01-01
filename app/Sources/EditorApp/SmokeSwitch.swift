import AppKit
import Engine

/// Many changes from one clip to the next, as fast as a person or faster: `smoke.sh switching`.
/// An app that crashes on the way ends the run with another exit code than 0.
extension Smoke.Run {
    mutating func switching(clips folder: URL, changes: Int) async throws {
        model.open(folder)
        try await wait("the folder") { if case .read = model.folder { true } else { false } }
        let clips = model.entries.filter { $0.clip != nil }
        guard clips.count > 1 else { throw Failure("switching needs two clips, there are \(clips.count)") }
        model.viewer.player.isMuted = true
        var shown = 0
        for change in 0..<changes {
            let entry = clips[change % clips.count]
            model.selection = entry.url
            try await wait("\(entry.name) in the viewer, change \(change)") { model.viewer.state != .opening }
            guard model.viewer.state == .ready else {
                return check(false, "change \(change): \(entry.name) opens: \(model.viewer.failureDetail ?? "no detail")")
            }
            shown += 1
            // The next change comes at another moment each time, from at once to 60 ms later:
            // the player view still asks the clip about its tracks then.
            try await Task.sleep(for: .milliseconds(change % 13 * 5))
            if change % 100 == 99 {
                print("smoke:        \(change + 1) clip changes")
                fflush(stdout)
            }
        }
        check(shown == changes, "switching: \(shown) of \(changes) clip changes shown, the app still runs")
    }
}
