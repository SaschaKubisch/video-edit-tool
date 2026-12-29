import AVFoundation
import Testing
import TestClips
@testable import Engine

struct PlaybackTests {
    init() { registerProfessionalFormats() }

    private func clip(_ name: String, frames: Int, fps: Int = 24, width: Int = 320, height: Int = 180) -> Clip {
        Clip(url: URL(fileURLWithPath: "/clips/\(name)"), frameCount: frames, rate: FrameRate(fps, 1),
             width: width, height: height, hasAudio: false)
    }

    // Step 2: the film is visible.

    @Test func theFirstClipSetsTheFilmRateAndTheClipsLieOneAfterTheOther() throws {
        let a = clip("a.mov", frames: 50, fps: 25), b = clip("b.mov", frames: 30, fps: 25)

        var film = try Film.adding(a, to: nil)
        film = try Film.adding(b, to: film)

        #expect(film.rate == FrameRate(25, 1) && film.size == .new)
        #expect(film.placements.map(\.start) == [0, 50])
        #expect(film.placements.map(\.segment.clip.name) == ["a.mov", "b.mov"])
        #expect(film.frameCount == 80)
        #expect(throws: (any Error).self) { try Film.adding(clip("c.mov", frames: 10, fps: 30), to: film) }
    }

    @Test func theRulerAndThePlayheadShareOneScale() {
        let scale = TimelineScale(frameCount: 2500, width: 1000)

        #expect(scale.x(ofFrame: 0) == 0 && scale.x(ofFrame: 1250) == 500 && scale.x(ofFrame: 2500) == 1000)
        #expect(scale.frame(atX: 500) == 1250)
        #expect(scale.frame(atX: -20) == 0)
        #expect(scale.frame(atX: 4000) == 2499)  // the last frame of the film
        // 100 s on 1000 points: a label every 10 s, so that labels do not touch.
        #expect(scale.ticks(rate: FrameRate(25, 1)).map(\.frame) == Array(stride(from: 0, through: 2500, by: 250)))
        #expect(scale.ticks(rate: FrameRate(25, 1))[7].label == "1:10")
        #expect(TimelineScale(frameCount: 0, width: 1000).ticks(rate: FrameRate(25, 1)).isEmpty)
    }
}
