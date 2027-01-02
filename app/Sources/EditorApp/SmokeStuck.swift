import AVFoundation
import Engine

/// What the window does when playback or an export stands still (ticket 0032). Neither
/// can be made to happen at will, so the player is paused from outside the app's controls
/// and the export's progress is held.
extension Smoke.Run {
    mutating func stuckStates(out: URL) async throws {
        let viewer = model.viewer
        model.movePlayhead(to: 0)
        try await wait("the film in the viewer", seconds: 30) { viewer.film != nil && viewer.state == .ready && !viewer.seeking }
        viewer.player.isMuted = true
        viewer.seek(toFrame: 0)
        try await wait("the seek") { !viewer.seeking }

        let before = viewer.recoveries
        viewer.togglePlay()
        try await wait("the film to play") { viewer.frame >= 6 }
        viewer.player.pause()  // not by the app's button
        try await wait("the film going on by itself", seconds: 30) { viewer.recoveries > before && viewer.player.rate > 0 }
        check(viewer.stopped == nil, "stuck: a pause nobody asked for is followed by playing on")
        try await shot("walkthrough-90-playing-on-by-itself")

        viewer.pause()
        viewer.seek(toFrame: 0)
        try await wait("the seek") { !viewer.seeking }
        viewer.togglePlay()
        // Paused again and again, so that it never gets on.
        try await wait("the film to be given up", seconds: 60) {
            if viewer.player.rate != 0 { viewer.player.pause() }
            return viewer.stopped != nil
        }
        check(!viewer.playing && viewer.player.rate == 0, "stuck: a film that cannot go on stops, and the window says so")
        try await shot("walkthrough-91-playback-stopped")

        let export = ExportModel(model: model)
        model.exporting = export
        try await wait("the export sheet") { window?.attachedSheet != nil }
        export.folder = out
        export.name = "stands still"
        export.stallLimit = 3
        let hold = DispatchSemaphore(value: 0)
        export.atProgress = { if $0 > 0.4 { hold.wait(); hold.signal() } }
        export.start()
        try await wait("the export to be ended", seconds: 60) { !export.running }
        let left = try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.contains("stands still") }
        if case .failed(let reason) = export.state {
            check(reason.contains("no progress") && left.isEmpty, "stuck: the export ends with its message and no file (\(left))")
        } else {
            check(false, "stuck: the export ends (\(export.state))")
        }
        try await shot("walkthrough-92-export-no-progress")
        hold.signal()
        model.exporting = nil
    }
}
