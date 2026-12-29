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

    // Step 3: cuts play in a row.

    @MainActor @Test func theFilmPlaysAcrossACutFromTheSameCompositionAtTheSizeOfTheViewer() async throws {
        let folder = try TemporaryFolder()
        var film: Film?
        for name in ["a.mov", "b.mov"] {
            let url = folder.url.appendingPathComponent(name)
            try await TestClips.write(to: url, frames: 24, width: 640, height: 360, fps: 24)
            film = try Film.adding(try await openClip(url), to: film)
        }
        var cut = try #require(film)
        try cut.apply(.setSize(FrameSize(width: 1280, height: 720)))
        let composed = try await composition(for: cut)

        let item = composed.playerItem(fitting: CGSize(width: 320, height: 200))

        // Invariant I2: what plays is the composition itself, only rendered smaller.
        #expect(item.asset === composed.composition)
        #expect(item.videoComposition?.renderScale == 0.25)
        #expect(item.videoComposition?.renderSize == composed.videoComposition?.renderSize)
        #expect(item.videoComposition?.instructions.count == 2)

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        player.play()
        var reds: [Int: Int] = [:]  // film frame: red level of its picture
        var sizes: Set<String> = []
        let end = ContinuousClock.now + .seconds(20)
        while (reds.keys.max() ?? 0) < 47, ContinuousClock.now < end {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            var shown = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
                let middle = CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
                    + CVPixelBufferGetWidth(buffer) / 2 * 4
                reds[cut.rate.frame(at: shown)] = Int(bytes[middle + 2])
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
                sizes.insert("\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer))")
            }
            try await Task.sleep(for: .milliseconds(2))
        }

        #expect(sizes == ["320x180"])
        // Frames around the cut: the last ones of a.mov, then the first ones of b.mov.
        for (frame, red) in reds {
            #expect(abs(red - TestClips.colour(frame % 24).x) <= 3, "film frame \(frame) shows red \(red)")
        }
        #expect(reds.count > 30, "\(reds.count) of 48 frames")
        #expect(reds.keys.contains { (20..<24).contains($0) } && reds.keys.contains { (24..<28).contains($0) })
    }
}
