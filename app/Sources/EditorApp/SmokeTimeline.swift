import AVFoundation
import AppKit
import Engine

/// The timeline part of the smoke run, on the generated clips.
extension Smoke.Run {
    mutating func timeline(clips: URL) async throws {
        let viewer = model.viewer
        for name in ["a.mov", "c.mp4"] {
            model.selection = model.entries.first { $0.name == name }?.url
            try await wait("\(name) in the viewer") { viewer.state == .ready }
            check(model.canAddToTimeline, "\(name) can be added to the timeline")
            model.addToTimeline()
        }
        check(model.film?.frameCount == 168 && model.film?.rate == FrameRate(24, 1) && model.film?.size == .new,
              "timeline: two clips, 168 frames, 24 fps from the first clip, film 3840x2160")
        try await shot("walkthrough-15-timeline")

        // A click on the ruler: frame 130 of the film is frame 10 of c.mp4.
        model.movePlayhead(to: 130)
        try await wait("the film in the viewer", seconds: 30) { viewer.state == .ready && !viewer.seeking }
        try await Task.sleep(for: .milliseconds(500))
        check(viewer.film == model.film && model.playhead == 130 && model.selection == nil,
              "timeline: the ruler moves the playhead to frame \(model.playhead) and the viewer shows the film")
        check(model.film != nil && viewer.composed?.composition.tracks(withMediaType: .video).count == 1,
              "invariant I2: the viewer plays the film's composition")
        try await shot("walkthrough-16-film-playhead")

        model.movePlayhead(to: 100)
        try await wait("the seek") { !viewer.seeking }
        viewer.player.isMuted = true
        viewer.togglePlay()
        try await wait("playing across the cut") { model.playhead >= 135 }
        check(viewer.playing, "timeline: the film plays across the cut, playhead on frame \(model.playhead)")
        try await shot("walkthrough-17-film-playing")
        viewer.togglePlay()

        model.selection = model.entries.first { $0.name == "b.mov" }?.url
        try await wait("b.mov in the viewer") { viewer.state == .ready }
        model.addToTimeline()
        // 90 frames at 30 fps are 3 s, which are 72 frames of a 24 fps film.
        check(model.film?.frameCount == 240 && model.timelineNotice == nil && model.film?.rate == FrameRate(24, 1),
              "timeline: a clip of 30 fps joins the 24 fps film at its own speed, "
                  + "\(model.film?.frameCount ?? 0) frames \(model.timelineNotice ?? "")")
        try await shot("walkthrough-18-other-rate")
        model.undo()
        check(model.film?.frameCount == 168, "timeline: undo takes it off again")
    }
}
