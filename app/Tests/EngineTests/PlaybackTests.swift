import AVFoundation
import Testing
import TestClips
@testable import Engine

extension OneAtATime {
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
        // A clip of another rate joins at its own speed: 10 frames at 30 fps are 8 at 25.
        let more = try Film.adding(clip("c.mov", frames: 10, fps: 30), to: film)
        #expect(more.rate == FrameRate(25, 1) && more.segments.map(\.count) == [50, 30, 8])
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

    // Step 4: smoothness is measured.

    @Test func framesThatDoNotArriveAreDroppedAndFramesAfterHalfTheirTimeAreLate() {
        let rate = FrameRate(25, 1)  // a frame every 40 ms
        let arrivals = [(0, 0.001), (1, 0.041), (1, 0.043), (2, 0.085), (4, 0.230), (5, 0.201)]
            .map { FrameArrival(frame: $0.0, time: $0.1) }

        let result = PlaybackTally(arrivals, from: 0, through: 6, rate: rate)

        #expect(result.expected == 7 && result.shown == 5)
        #expect(result.dropped == [3, 6])
        #expect(result.late == [4])  // due at 160 ms, there at 230 ms
        #expect(abs(result.worstDelayMs - 70) < 0.001)
    }

    @Test func aDroppedPictureAwayFromAStartOrACutAndOneThatStaysOverHalfASecondAreFaults() {
        let rate = FrameRate(25, 1), cuts = [125, 250]
        func faults(_ dropped: [Int], hold: Double = 60) -> [String] {
            playbackFaults(dropped: dropped, from: 0, cuts: cuts, rate: rate, longestHoldMs: hold)
        }

        // The first second and half a second after a cut may lose a picture.
        #expect(faults([]).isEmpty)
        #expect(faults([1, 24, 125, 136, 251]).isEmpty)
        #expect(faults([25]).count == 1)
        #expect(faults([124]).count == 1)
        #expect(faults([137]).count == 1)
        // A picture may stand for half a second, not longer: on the screen, or because 12 in a
        // row never came (13 frames of 40 ms).
        #expect(faults([], hold: 500).isEmpty)
        #expect(faults([], hold: 501).count == 1)
        #expect(faults(Array(125..<136)).isEmpty)
        #expect(faults(Array(125..<137)).count == 1)
        // The stall that was seen: at a cut, and far too long.
        #expect(faults(Array(250..<371), hold: 4900).count == 3)
    }

    @MainActor @Test func theMeterSeesTheFramesOfAPlayingFilm() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("a.mov")
        try await TestClips.write(to: url, frames: 48, width: 320, height: 180, fps: 24)
        let film = try Film.adding(try await openClip(url), to: nil)
        let item = try await composition(for: film).playerItem()
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause

        let meter = FrameMeter(item: item, rate: film.rate)
        meter.start()
        player.play()
        let end = ContinuousClock.now + .seconds(20)
        while player.currentTime().seconds < 2, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        let measured = await meter.stop()

        let result = PlaybackTally(measured.arrivals, from: 1, through: 47, rate: film.rate)
        #expect(result.shown > 30, "\(result.shown) of \(result.expected)")
        #expect(measured.longestPollGapMs > 0)
    }

    /// A player that gets another picture size while it plays stops and prepares again, and the
    /// picture stands for most of a second. The viewer's size changes whenever a bar under it does.
    @MainActor @Test func aPlayingItemKeepsItsPictureSizeUntilThePlayerStops() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("wide.mov")
        try await TestClips.write(to: url, frames: 48, width: 640, height: 240, fps: 24)
        let wide = try await openClip(url)
        var film = Film(rate: wide.rate)
        try film.apply(.setSize(FrameSize(width: 320, height: 180)))
        try film.apply(.append(wide, start: 0, count: 48))
        let composed = try await composition(for: film)
        let item = composed.playerItem(fitting: CGSize(width: 160, height: 90))
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        #expect(item.videoComposition?.renderScale == 0.5)

        player.play()
        composed.refit(item, of: player, to: CGSize(width: 240, height: 135))
        #expect(item.videoComposition?.renderScale == 0.5, "the size changed while the player played")
        player.pause()
        composed.refit(item, of: player, to: CGSize(width: 240, height: 135))
        #expect(item.videoComposition?.renderScale == 0.75)
    }

    @Test func twoOverlappingClipsAreBothInThePicture() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("a.mov")
        try await TestClips.write(to: url, frames: 24, width: 320, height: 180, fps: 24)
        let a = try await openClip(url)

        let composed = try await overlapComposition(a, a, upperStart: 10, frames: 12, size: FrameSize(width: 320, height: 180))

        #expect(composed.composition.tracks(withMediaType: .video).count == 2)
        let generator = AVAssetImageGenerator(asset: composed.composition)
        generator.videoComposition = composed.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: a.rate.time(ofFrame: 3)).image
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -160, y: -90, width: 320, height: 180))
        // Frame 3 under frame 13, half and half: between their two reds, away from both.
        let lower = TestClips.colour(3).x, upper = TestClips.colour(13).x
        #expect((lower + 8)...(upper - 8) ~= Int(pixel[0]), "\(pixel[0]), between \(lower) and \(upper)")
    }
}
}
