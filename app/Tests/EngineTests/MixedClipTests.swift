import AVFoundation
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

private let pal = FrameRate(25, 1), ntsc = FrameRate(30000, 1001), screen = FrameRate(60, 1)

/// A clip whose frames carry their number, at any rate, with a tone between two of its
/// times as its sound.
private func numbered(_ folder: TemporaryFolder, _ name: String, _ rate: FrameRate, frames: Int,
                      width: Int = 384, height: Int = 216, tone: (from: Double, to: Double, loudness: Double)? = nil,
                      times: [CMTime]? = nil, end: CMTime? = nil, edges: Bool = false) async throws -> Clip {
    let url = folder.url.appendingPathComponent(name)
    let seconds = end?.seconds ?? Double(frames) / rate.perSecond
    let track = tone.map {
        TestRecordings.tone(seconds: seconds, from: $0.from, to: $0.to, loudness: $0.loudness)
    }
    try await TestClips.write(to: url, frames: frames, width: width, height: height,
                              fps: Int(rate.perSecond.rounded()), edges: edges, track: track,
                              frameDuration: rate.time(ofFrame: 1), times: times, end: end, numbered: true)
    return try await openClip(url)
}

/// The number in a picture of a film, where the clip's picture lies at `placed` in it.
private func number(_ bytes: UnsafePointer<UInt8>, row: Int, width: Int, height: Int, placed: CGRect) -> Int {
    TestClips.numberCells(width: 1000, height: 1000).enumerated().reduce(0) { sum, cell in
        let x = Int(placed.minX + placed.width * CGFloat(cell.element.x.lowerBound + cell.element.x.upperBound) / 2000)
        let y = Int(placed.minY + placed.height * CGFloat(cell.element.y.lowerBound + cell.element.y.upperBound) / 2000)
        guard x >= 0, x < width, y >= 0, y < height else { return sum }
        return sum | (bytes[y * row + x * 4 + 1] > 127 ? 1 << cell.offset : 0)
    }
}

/// The numbers in every frame of a file, decoded one after the other.
private func numbers(inFile url: URL) async throws -> [Int] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    nonisolated(unsafe) let pictures = track  // only read, and only on the thread below
    return try await onOwnThread {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: pictures, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        reader.startReading()
        var found: [Int] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            found.append(number(CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self),
                                row: CVPixelBufferGetBytesPerRow(buffer), width: width, height: height,
                                placed: CGRect(x: 0, y: 0, width: width, height: height)))
        }
        return found
    }
}

/// A picture as RGB points, counted from the top.
private struct Picture {
    let width: Int, height: Int
    var bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: image.colorSpace!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        self.bytes = bytes
    }

    subscript(x: Int, y: Int) -> SIMD3<Int> {
        let at = (y * width + x) * 4
        return SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }

    func number(placed: CGRect? = nil) -> Int {
        // The bytes are RGBA here: green is the second of each point, as in BGRA.
        bytes.withUnsafeBufferPointer {
            EngineTests.number($0.baseAddress!, row: width * 4, width: width, height: height,
                               placed: placed ?? CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}

private func difference(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int {
    max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
}

private func generator(_ asset: AVAsset, _ composition: AVVideoComposition? = nil) -> AVAssetImageGenerator {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.videoComposition = composition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return generator
}

private func picture(_ generator: AVAssetImageGenerator, _ frame: Int, _ rate: FrameRate) async throws -> Picture {
    Picture(try await generator.image(at: rate.time(ofFrame: frame)).image)
}

/// The clip's frame that is on screen at each film frame, from the times alone: film frame
/// `f` of a segment is `start + f` film frames into the clip.
private func expected(_ film: Film) -> [Int] {
    film.segments.flatMap { segment in
        (0..<segment.count).map { frame in
            let clip = segment.clip.rate
            return (segment.start + frame) * film.rate.seconds * clip.frames / (film.rate.frames * clip.seconds)
        }
    }
}

extension OneAtATime {
/// Clips of other sizes and frame rates in one film (ticket 0027).
@MainActor struct MixedClipTests {
    init() { registerProfessionalFormats() }

    // MARK: - Frames and time, without files

    @Test func aFilmTakesClipsOfOtherRatesAtTheRateOfItsFirst() throws {
        let camera = clipOnPaper("a.mov", frames: 100), recording = clipOnPaper("s.mov", frames: 100, rate: screen)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)
        film = try Film.adding(clipOnPaper("n.mov", frames: 300, rate: ntsc), to: film)
        // 100 frames at 60 fps are 41.67 film frames at 25, 300 at 29.97 are 250.25: whole ones count.
        #expect(film.rate == pal && film.segments.map(\.count) == [100, 41, 250])
        try film.apply(.move(2, before: 1))
        try film.apply(.delete(1))
        #expect(film.rate == pal, "the rate stays that of the clip the film began with")

        var fast = try Film.adding(recording, to: nil)
        fast = try Film.adding(camera, to: fast)
        #expect(fast.rate == screen && fast.segments.map(\.count) == [100, 240])

        let blink = clipOnPaper("b.mov", frames: 2, rate: screen)
        #expect(throws: (any Error).self) { try film.apply(.append(blink, start: 0, count: 1)) }
        // No clip reaches beyond its material: 41 of the recording, and no more.
        #expect(throws: (any Error).self) { try film.apply(.trim(2, start: 0, count: 42)) }
        #expect(throws: (any Error).self) { try film.apply(.trim(2, start: 41, count: 1)) }
        try film.apply(.trim(2, start: 40, count: 1))
        try film.apply(.trim(2, start: 0, count: 41))
    }

    @Test func aLongClipKeepsEveryFrameNumberWhole() {
        // Two hours at 29.97: no rounding of seconds may add or lose a frame.
        let long = clipOnPaper("long.mov", frames: 215_784, rate: ntsc)
        #expect(long.frames(at: ntsc) == 215_784)
        #expect(long.frames(at: pal) == 179_999)
        #expect(long.frames(at: screen) == 431_999)
        for rate in [pal, ntsc, screen] {
            let count = long.frames(at: rate)
            #expect(rate.time(ofFrame: count) <= ntsc.time(ofFrame: long.frameCount), "\(rate)")
            #expect(rate.time(ofFrame: count + 1) > ntsc.time(ofFrame: long.frameCount), "\(rate)")
        }
    }

    @Test func editsOfAClipOfAnotherRateStayExactAndUndo() throws {
        let camera = clipOnPaper("a.mov", frames: 100), recording = clipOnPaper("s.mov", frames: 600, rate: screen)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)  // 250 film frames
        // A dragged end stops where the material ends, and snaps as before.
        #expect(film.trimmed(2, .end, by: 900)! == (0, 250))
        try film.apply(.trim(2, start: 10, count: 100))
        #expect(film.trimmed(2, .end, by: 900)! == (10, 240))
        #expect(film.trimmed(2, .start, by: -900)! == (0, 110))
        #expect(film.trimmed(2, .end, by: -47, snapTo: [150], within: 5)! == (10, 50))

        let document = FilmDocument()
        let manager = try #require(document.undoManager)
        document.perform("Add") { $0.film = film }
        let before = film
        document.perform("Split") { try? $0.film?.apply(.split(2, at: 137)) }
        let split = try #require(document.film)
        #expect(split.segments.map(\.start) == [0, 10, 47] && split.segments.map(\.count) == [100, 37, 63])
        // The playhead stays on its picture.
        #expect(split.frame(following: before, at: 150) == 150)
        document.perform("Move") { try? $0.film?.apply(.move(3, before: 1)) }
        let moved = try #require(document.film)
        #expect(moved.frame(following: split, at: 150) == 13)
        manager.undo()
        manager.undo()
        #expect(document.film == before)
        manager.redo()
        #expect(document.film == split)
    }

    @Test func aMixedFilmIsSavedAndReadWithTheSameFrames() throws {
        let camera = clipOnPaper("a.mov", frames: 100), recording = clipOnPaper("s.mov", frames: 600, rate: screen)
        let varying = Clip(url: URL(fileURLWithPath: "/nowhere/v.mov"), frameCount: 300, rate: screen, width: 3440,
                           height: 1440, hasAudio: false, bytes: 5, variable: true)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)
        film = try Film.adding(varying, to: film)
        try film.apply(.trim(2, start: 7, count: 91))
        try film.apply(.framing(2, .fill))
        try film.apply(.framing(3, .fit))

        let data = try FilmFile.data(for: film)
        let read = try #require(try FilmFile.film(from: data))

        #expect(read == film)
        #expect(try FilmFile.data(for: read) == data)
    }

    /// As the app wrote it before this ticket: no rate of a clip, no picture setting.
    @Test func aFilmSavedBeforeOpensWithTheSameFrames() throws {
        let saved = """
        {"format": "video-edit-film", "version": 1, "size": {"width": 3840, "height": 2160},
         "rate": {"frames": 30000, "seconds": 1001},
         "clips": [{"path": "/nowhere/a.mov", "bytes": 9, "frames": 300, "width": 4096, "height": 2160,
                    "sound": true}],
         "segments": [{"id": 1, "clip": 0, "start": 30, "count": 270}, {"id": 2, "clip": 0, "start": 0, "count": 12}]}
        """
        let film = try #require(try FilmFile.film(from: Data(saved.utf8)))
        #expect(film.rate == ntsc && film.segments.map(\.start) == [30, 0] && film.segments.map(\.count) == [270, 12])
        #expect(film.segments.allSatisfy { $0.framing == .asIs && $0.clip.rate == ntsc && !$0.clip.variable })
        let again = String(decoding: try FilmFile.data(for: film), as: UTF8.self)
        #expect(!again.contains("framing") && !again.contains("variable"), "\(again)")
    }

    // A frame count times two rates does not fit in a whole number of 64 bits.

    @Test func aFilmFileAtItsBoundsIsReadOrRefusedAndDoesNotCrash() throws {
        func file(film: (Int, Int), clip: (Int, Int), frames: Int, start: Int = 0) -> Data {
            Data("""
            {"format": "video-edit-film", "version": 1, "size": {"width": 3840, "height": 2160},
             "rate": {"frames": \(film.0), "seconds": \(film.1)},
             "clips": [{"path": "/nowhere/a.mov", "bytes": 9, "frames": \(frames), "width": 640, "height": 360,
                        "sound": true, "rate": {"frames": \(clip.0), "seconds": \(clip.1)}}],
             "segments": [{"id": 1, "clip": 0, "start": \(start), "count": 10}]}
            """.utf8)
        }
        let most = (10_000_000, 1), least = (1, 10_000_000)
        let film = try #require(try FilmFile.film(from: file(film: most, clip: least, frames: 100_000_000)))
        let material = film.segments[0].clip.frames(at: film.rate)
        #expect(material > 0 && film.frameCount == 10)
        // The last stretch the material allows still has a time.
        var end = film
        try end.apply(.trim(1, start: material - 10, count: 10))
        #expect(end.rate.time(ofFrame: material).isNumeric)
        for frames in [-100_000_000, Int.min, 0] {
            #expect(throws: Failure.self) { try FilmFile.film(from: file(film: most, clip: least, frames: frames)) }
        }
        #expect(throws: Failure.self) {
            try FilmFile.film(from: file(film: most, clip: least, frames: 100_000_000, start: Int.max))
        }
    }

    @Test func aRateWithALargeTimescaleCountsItsFramesExactly() {
        // As a file may name 29.97: nanoseconds. One hour of it, times such a rate.
        let fine = FrameRate(1_000_000_000, 33_366_667)
        let clip = clipOnPaper("p.mov", frames: 108_000, rate: fine)
        #expect(clip.frames(at: fine) == 108_000)
        #expect(clip.frames(at: pal) == 90_090)  // 108000 * 0.033366667 s * 25 = 90090.0009
    }

    @Test func aRateBelowOnePictureAnHourIsNotTaken() {
        // A damaged file may name any duration: its number times a rate holds in no integer.
        let never = CMTime(value: 1 << 62, timescale: 1)
        #expect(FrameRate(minimumFrameDuration: never, nominal: 0) == nil)
        #expect(FrameRate(minimumFrameDuration: never, nominal: 25) == pal)
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 3601, timescale: 1), nominal: 0) == nil)
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 3600, timescale: 1), nominal: 0) == FrameRate(1, 3600))
        #expect(FrameRate(minimumFrameDuration: .invalid, nominal: 0.0001) == nil)
    }

    // MARK: - The sizing rule

    @Test func withNothingChosenNothingIsEnlarged() {
        let film = FrameSize.new
        func scale(_ width: Int, _ height: Int, _ framing: Framing = .asIs, in frame: FrameSize = film) -> Double {
            framingScale(width: width, height: height, in: frame, framing)
        }
        // The user, 1 January 2027: the ultrawide recording at its own size, bars all round.
        #expect(scale(3440, 1440) == 1)
        #expect(scale(1280, 720) == 1)
        // The camera's two shapes as settled before.
        #expect(scale(4096, 2160) == 1)  // 2160 high: filled, the sides cut
        #expect(scale(4096, 1720) == 3840.0 / 4096)
        // Larger than the film: all of it is seen.
        #expect(scale(5120, 2880) == 0.75)
        #expect(scale(2160, 3840) == 2160.0 / 3840)
        #expect(scale(4096, 2160, in: FrameSize(width: 1920, height: 1080)) == 0.5)
        // The settled shape below the film's size is not enlarged either.
        #expect(scale(2048, 1080) == 1)
        // What the user asks for.
        #expect(scale(3440, 1440, .fit) == 3840.0 / 3440)
        #expect(scale(3440, 1440, .fill) == 1.5)
        #expect(scale(4096, 2160, .fit) == 3840.0 / 4096)
        #expect(scale(4096, 1720, .fill) == 2160.0 / 1720)
    }

    // MARK: - Pictures and sound of generated clips

    /// 25, 29.97 and 60 fps in one film, begun at each of them in turn.
    @Test(arguments: [[pal, ntsc, screen], [screen, pal, ntsc], [ntsc, screen, pal]])
    func everyFilmFrameShowsThePictureAndSoundOfItsTime(rates: [FrameRate]) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        var film: Film?
        var tones: [Double] = []
        for (index, rate) in rates.enumerated() {
            // Two seconds each, with a tone from 0.8 to 1.2 s of the clip.
            let loudness = [0.5, 0.25, 0.12][index]
            let clip = try await numbered(clips, "\(index).mov", rate, frames: Int((2 * rate.perSecond).rounded()),
                                          tone: (0.8, 1.2, loudness))
            #expect(!clip.variable && clip.rate == rate, "\(clip.rate)")
            tones.append(loudness)
            film = try Film.adding(clip, to: film)
        }
        var made = try #require(film)
        try made.apply(.setSize(FrameSize(width: 384, height: 216)))
        // The samples are checked at the level they were recorded at.
        try made.apply(.levels(.off))
        // Every piece begins inside its clip, so that a start is converted too.
        let start = made.rate.frame(at: CMTime(value: 3, timescale: 10))
        for segment in made.segments {
            try made.apply(.trim(segment.id, start: start, count: segment.count - start))
        }
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(made, to: target)

        let wanted = expected(made)
        let written = try await Written(target)
        #expect(written.frames == made.frameCount)
        #expect(abs(written.seconds - made.rate.time(ofFrame: made.frameCount).seconds) < 0.001)
        let shown = try await numbers(inFile: target)
        let wrong = shown.indices.filter { $0 >= wanted.count || shown[$0] != wanted[$0] }
        #expect(shown.count == wanted.count && wrong.isEmpty,
                "\(wrong.count) wrong, first at \(wrong.first ?? -1): \(wrong.first.map { shown[$0] } ?? -1)")
        // The viewer's composition draws the same.
        let composed = try await composition(for: made)
        let viewer = generator(composed.composition, composed.videoComposition)
        for frame in stride(from: 0, to: made.frameCount, by: 7) {
            let seen = try await picture(viewer, frame, made.rate).number()
            #expect(seen == wanted[frame], "viewer, frame \(frame): \(seen) not \(wanted[frame])")
        }
        // The tone of each piece lies 0.5 to 0.9 s after the piece begins, at its loudness.
        let heard = try #require(try await Heard(target))
        for (index, placed) in made.placements.enumerated() {
            let from = made.rate.time(ofFrame: placed.start).seconds, early = made.rate.time(ofFrame: start).seconds
            let level = tones[index] / 2.0.squareRoot()
            for (at, sounds) in [(0.8 - early - 0.08, false), (0.8 - early + 0.03, true), (1.2 - early - 0.08, true),
                                 (1.2 - early + 0.03, false)] {
                let loud = heard.loudness(channel: 0, from: from + at, to: from + at + 0.05)
                #expect(sounds ? abs(loud - level) < level * 0.15 : loud < 0.01,
                        "piece \(index) at \(at) s: \(loud)")
            }
        }
    }

    @Test func aLongClipOfAnotherRateDoesNotDrift() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // 100 s at 29.97 in a film of 25 fps.
        let long = try await numbered(clips, "long.mov", ntsc, frames: 2997, width: 160, height: 90)
        var film = Film(rate: pal, size: FrameSize(width: 160, height: 90))
        try film.apply(.append(long, start: 0, count: long.frames(at: pal)))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let shown = try await numbers(inFile: target), wanted = expected(film)
        let wrong = shown.indices.filter { $0 >= wanted.count || shown[$0] != wanted[$0] }
        #expect(film.frameCount == 2499 && shown.count == 2499 && wrong.isEmpty,
                "\(shown.count) frames, \(wrong.count) wrong, first at \(wrong.first ?? -1)")
    }

    @Test func thePartsOfASplitClipShowTheSameFramesAsBefore() async throws {
        let clips = try TemporaryFolder()
        let camera = try await numbered(clips, "a.mov", pal, frames: 25)
        let recording = try await numbered(clips, "s.mov", screen, frames: 150)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)
        try film.apply(.setSize(FrameSize(width: 384, height: 216)))
        func shown(_ film: Film) async throws -> [Int] {
            let composed = try await composition(for: film)
            let viewer = generator(composed.composition, composed.videoComposition)
            var all: [Int] = []
            for frame in 0..<film.frameCount { all.append(try await picture(viewer, frame, film.rate).number()) }
            return all
        }
        let whole = try await shown(film)
        #expect(whole == expected(film))
        // Cut at frames that fall between two pictures of the recording.
        var parts = film
        for at in [26, 33, 34, 70] {
            try parts.apply(.split(try #require(parts.placement(at: at)).segment.id, at: at))
        }
        #expect(parts.segments.count == 6)
        #expect(try await shown(parts) == whole)
    }

    /// The player, not only a reader or a still: across the cut from 25 to 60 fps every
    /// picture it hands out is the one of its film frame, and it reaches the end.
    @Test func aMixedFilmPlaysAcrossTheCutWithThePicturesOfItsTimes() async throws {
        let clips = try TemporaryFolder()
        let camera = try await numbered(clips, "a.mov", pal, frames: 25)
        let recording = try await numbered(clips, "s.mov", screen, frames: 90)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)
        try film.apply(.setSize(FrameSize(width: 384, height: 216)))
        let composed = try await composition(for: film)
        let item = composed.playerItem()
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause

        player.play()
        var seen: [Int: Int] = [:]  // film frame: the number in its picture
        let end = ContinuousClock.now + .seconds(30)
        while (seen.keys.max() ?? 0) < film.frameCount - 2, ContinuousClock.now < end {
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            var shown = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: time),
               let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) {
                CVPixelBufferLockBaseAddress(buffer, .readOnly)
                let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
                seen[film.rate.frame(at: shown)] = number(
                    CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self),
                    row: CVPixelBufferGetBytesPerRow(buffer), width: width, height: height,
                    placed: CGRect(x: 0, y: 0, width: width, height: height))
                CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
            }
            try await Task.sleep(for: .milliseconds(2))
        }

        let wanted = expected(film)
        for (frame, picture) in seen where frame < wanted.count {
            #expect(picture == wanted[frame], "film frame \(frame) shows \(picture), not \(wanted[frame])")
        }
        #expect((seen.keys.max() ?? 0) >= film.frameCount - 2 && seen.keys.contains { $0 > 25 }
                && seen.keys.contains { $0 < 25 }, "\(seen.count) of \(film.frameCount) frames")
    }

    // MARK: - Variable frame rate

    @Test func aVaryingFrameRateIsSeenAndShownAtItsTimes() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // As a screen recorder writes: 60 a second while something moves, nothing while not.
        let ticks = Array(0..<30) + [75, 120] + Array(121..<150) + [170, 200, 201, 202]
        let times = ticks.map { CMTime(value: CMTimeValue($0), timescale: 60) }
        let clip = try await numbered(clips, "v.mov", screen, frames: times.count, times: times,
                                      end: CMTime(value: 240, timescale: 60))
        #expect(clip.variable && clip.rate == screen && clip.frameCount == 240,
                "\(clip.variable) \(clip.rate) \(clip.frameCount)")
        let steady = try await numbered(clips, "c.mov", screen, frames: 60)
        #expect(!steady.variable)

        for rate in [pal, screen, ntsc] {
            var film = Film(rate: rate, size: FrameSize(width: 384, height: 216))
            try film.apply(.append(clip, start: 0, count: clip.frames(at: rate)))
            let target = out.url.appendingPathComponent("\(rate.frames).mp4")

            try await export(film, to: target)

            // The picture on screen at a time is the last one that began by then.
            let wanted = (0..<film.frameCount).map { frame in
                let now = rate.time(ofFrame: frame)
                return times.lastIndex { $0 <= now }!
            }
            let shown = try await numbers(inFile: target)
            #expect(shown == wanted, "\(rate.frames): \(zip(shown, wanted).filter { $0 != $1 }.count) of \(wanted.count) wrong, \(shown.count) frames")
            let composed = try await composition(for: film)
            let viewer = generator(composed.composition, composed.videoComposition)
            for frame in stride(from: 0, to: film.frameCount, by: 5) {
                let seen = try await picture(viewer, frame, rate).number()
                #expect(seen == wanted[frame], "viewer \(rate.frames), frame \(frame): \(seen) not \(wanted[frame])")
            }
        }
        // The clip alone, as the viewer shows it from the list.
        let preview = try Film.preview(of: clip)
        #expect(preview.rate == screen && preview.frameCount == 240)
    }

    /// As a phone writes 30 a second: in six hundredths of a second, most steps 20, a few
    /// 19 or 21, so that the shortest step names a rate the clip does not have.
    @Test func aPhonesUnevenStepsAreItsRateOnAverage() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // Picture 5 comes early, pictures 10 to 19 late.
        let times = (0..<60).map { frame in
            CMTime(value: CMTimeValue(20 * frame + (frame == 5 ? -1 : (10..<20).contains(frame) ? 1 : 0)), timescale: 600)
        }
        let thirty = FrameRate(30, 1)
        let clip = try await numbered(clips, "phone.mov", thirty, frames: times.count, times: times,
                                      end: CMTime(value: 1200, timescale: 600))
        #expect(clip.rate == thirty && clip.frameCount == 60 && !clip.variable,
                "\(clip.rate) \(clip.frameCount) \(clip.variable)")

        // Alone at its own size, where nothing has to be placed, and enlarged at 25 fps.
        for (name, rate, size) in [("own", thirty, (384, 216)), ("other", pal, (480, 270))] {
            var film = Film(rate: rate, size: FrameSize(width: size.0, height: size.1))
            try film.apply(.append(clip, start: 0, count: clip.frames(at: rate)))
            try film.apply(.framing(1, .fit))
            let target = out.url.appendingPathComponent("\(name).mp4")

            try await export(film, to: target)

            // The picture on screen at a time is the last one that began by then.
            let wanted = (0..<film.frameCount).map { frame in times.lastIndex { $0 <= rate.time(ofFrame: frame) }! }
            let shown = try await numbers(inFile: target)
            let wrong = zip(shown, wanted).filter { $0 != $1 }.count
            #expect(shown == wanted, "\(name): \(shown.count) of \(wanted.count) frames, \(wrong) wrong")
        }
    }

    /// A screen recording with one channel beside a camera with more, in either order: one
    /// channel is heard on both sides, and no clip loses channels to the clip before it.
    @Test(arguments: [[0, 1, 2], [1, 0, 2], [2, 1, 0]])
    func eachClipsSoundKeepsItsChannelsBesideClipsOfOtherCounts(order: [Int]) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // One channel, two, and four: the tone's loudness of each, and what is due left and right.
        let sounds: [([Double], Double, Double)] = [
            ([0.4], 0.4, 0.4), ([0.4, 0.2], 0.4, 0.2), ([0.1, 0.1, 0.3, 0.1], 0.4, 0.2),
        ]
        var film = Film(rate: pal, size: FrameSize(width: 160, height: 90))
        for index in order {
            let url = clips.url.appendingPathComponent("\(index).mov")
            try await TestClips.write(to: url, frames: 25, width: 160, height: 90, fps: 25, sound: sounds[index].0)
            try film.apply(.append(try await openClip(url), start: 0, count: 25))
        }
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let heard = try #require(try await Heard(target))
        for (second, index) in order.enumerated() {
            for (channel, due) in [sounds[index].1, sounds[index].2].enumerated() {
                let level = heard.loudness(channel: channel, from: Double(second) + 0.2, to: Double(second) + 0.8)
                #expect(abs(level - due / 2.0.squareRoot()) < 0.02, "clip \(index), channel \(channel): \(level)")
            }
        }
    }

    // MARK: - Fit, fill and enlarge

    /// A recording of the ultrawide shape and one larger than the film, at each setting:
    /// what is seen, and that the export holds the viewer's frame (invariant I2).
    @Test(arguments: Framing.allCases)
    func eachSettingIsTheSameInViewerAndExport(framing: Framing) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // A tenth of 3440x1440 and of 3840x2160; the large one is 800x336.
        let small = try await numbered(clips, "small.mov", screen, frames: 30, width: 344, height: 144, edges: true)
        let large = try await numbered(clips, "large.mov", pal, frames: 10, width: 800, height: 336, edges: true)
        var film = Film(rate: pal, size: FrameSize(width: 384, height: 216))
        try film.apply(.append(small, start: 0, count: small.frames(at: pal)))
        try film.apply(.append(large, start: 0, count: 10))
        for segment in film.segments { try film.apply(.framing(segment.id, framing)) }
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let composed = try await composition(for: film)
        let viewer = generator(composed.composition, composed.videoComposition)
        let exported = generator(AVURLAsset(url: target))
        let black = SIMD3(0, 0, 0)
        for (frame, clip, source) in [(5, small, 12), (film.segments[0].count + 5, large, 5)] {
            let a = try await picture(viewer, frame, film.rate), b = try await picture(exported, frame, film.rate)
            var off = 0, compared = 0
            for y in stride(from: 2, to: 216, by: 4) {
                for x in stride(from: 2, to: 384, by: 4) {
                    // Only away from hard borders, where H.264 mixes the halved colours.
                    let near = [a[x - 2, y], a[x + 1, y], a[x, y - 2], a[x, y + 1]]
                    guard near.allSatisfy({ difference($0, a[x, y]) < 10 }) else { continue }
                    compared += 1
                    if difference(a[x, y], b[x, y]) > 8 { off += 1 }
                }
            }
            #expect(off == 0 && compared > 3000, "\(framing) \(clip.name): \(off) of \(compared) points differ")
            let scale = framingScale(width: clip.width, height: clip.height, in: film.size, framing)
            let placed = CGRect(x: (384 - Double(clip.width) * scale) / 2, y: (216 - Double(clip.height) * scale) / 2,
                                width: Double(clip.width) * scale, height: Double(clip.height) * scale)
            #expect(b.number(placed: placed) == source && a.number(placed: placed) == source,
                    "\(framing) \(clip.name): \(a.number(placed: placed)) and \(b.number(placed: placed))")
            let isSmall = clip.width == 344
            // Above the middle: black above only when the picture leaves room there.
            let barAbove = framing == .fit || (framing == .asIs)
            #expect((difference(b[192, 4], black) <= 8) == barAbove, "\(framing) \(clip.name) top \(b[192, 4])")
            // At the left edge: black, the recording's edge colour, or cut into its middle.
            let left = b[3, 60]
            switch framing {
            case .asIs where isSmall: #expect(difference(left, black) <= 8, "\(left)")
            case .fill: #expect(difference(left, TestClips.colour(source)) <= 8, "cut \(left)")
            default: #expect(difference(left, TestClips.edge) <= 20, "whole \(left)")
            }
        }
    }

    @Test func aSettingIsAStepToUndoAndBothPartsOfASplitKeepIt() throws {
        var film = try Film.adding(clipOnPaper("a.mov", frames: 100), to: nil)
        let document = FilmDocument()
        let manager = try #require(document.undoManager)
        document.perform("Add") { $0.film = film }
        document.perform("Set Picture") { try? $0.film?.apply(.framing(1, .fill)) }
        #expect(manager.undoActionName == "Set Picture" && document.film?.segments.first?.framing == .fill)
        manager.undo()
        #expect(document.film == film)
        manager.redo()
        film = try #require(document.film)
        try film.apply(.split(1, at: 40))
        try film.apply(.trim(2, start: 50, count: 10))
        #expect(film.segments.map(\.framing) == [.fill, .fill])
        #expect(throws: (any Error).self) { try film.apply(.framing(9, .fit)) }
    }

    // MARK: - A screen recording

    @Test func aScreenRecordingKeepsItsColoursItsSoundAndGetsNoLook() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let turned = try cubeFile(in: clips, "turned.cube") { SIMD3($0.y, $0.z, $0.x) }
        let looks = LookFiles(gen5: turned, arriRec709: turned)
        let log = try await generated(clips, "log.mov", width: 384, height: 216, frames: 25, fps: 25)
        let url = clips.url.appendingPathComponent("screen.mov")
        try await TestClips.writeScreen(to: url, frames: 60, width: 344, height: 144, fps: 60, loudness: 0.25)
        let recording = try await openClip(url)
        #expect(try await gamma(of: AVURLAsset(url: url)).kind == .converted)
        var film = Film(rate: pal, size: FrameSize(width: 384, height: 216))
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        try film.apply(.append(log, start: 0, count: 25))
        try film.apply(.append(recording, start: 0, count: recording.frames(at: pal)))
        try film.apply(.colour(.clip(log.url, .log)))
        let target = out.url.appendingPathComponent("film.mp4")

        for looked in [true, false] {
            if !looked { try film.apply(.colour(.clip(log.url, .asRecorded))) }

            try await export(film, to: target, replace: true, looks: looks)

            let composed = try await composition(for: film, looks: looks)
            let viewer = generator(composed.composition, composed.videoComposition)
            let exported = generator(AVURLAsset(url: target))
            // The recording's own picture of film frame 30, which is 0.2 s into it.
            let own = try await picture(generator(AVURLAsset(url: url)), 12, screen)
            for (name, seenBy) in [("viewer", viewer), ("export", exported)] {
                let source = try await picture(seenBy, 30, pal)
                for index in TestClips.patches.indices {
                    let place = TestClips.patchPlaces(index)
                    let colour = own[Int(place.midX * 344), Int(place.midY * 144)]
                    #expect(difference(colour, TestClips.patches[index]) <= 8, "as recorded \(colour)")
                    // The recording lies at its own size, 20 from the left and 36 from the top.
                    let seen = source[20 + Int(place.midX * 344), 36 + Int(place.midY * 144)]
                    #expect(difference(seen, colour) <= 4, "\(name), look \(looked), patch \(index): \(seen) not \(colour)")
                }
                #expect(difference(source[4, 4], SIMD3(0, 0, 0)) <= 2, "\(name), look \(looked): bar \(source[4, 4])")
            }
            let heard = try #require(try await Heard(target))
            let level = 0.25 / 2.0.squareRoot()
            let loud = heard.loudness(channel: 0, from: 1.2, to: 1.8)
            #expect(abs(loud - level) < level * 0.15, "its own sound: \(loud)")
            #expect(heard.loudness(channel: 0, from: 0.2, to: 0.8) < 0.01, "the other clip has none")
        }
    }

    @Test func aRecordingOfTheSoundStaysAtItsOffsetInAFilmOfAnotherRate() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let camera = try await numbered(clips, "a.mov", pal, frames: 25)
        let recording = try await numbered(clips, "s.mov", screen, frames: 180)
        // A tone from 1.5 to 2 s of the recording, which runs 0.5 s ahead of the clip.
        let wav = clips.url.appendingPathComponent("s.wav")
        try TestRecordings.write(TestRecordings.tone(seconds: 4, from: 1.5, to: 2), to: wav)
        var film = try Film.adding(camera, to: nil)
        film = try Film.adding(recording, to: film)
        try film.apply(.setSize(FrameSize(width: 384, height: 216)))
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        try film.apply(.sound(.choose(clip: recording.url, recording: wav, measured: .seconds(0.5))))
        // From film frame 10 of the recording on, so that its tone lies at 1 - 0.4 s of it.
        try film.apply(.trim(2, start: 10, count: 65))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let heard = try #require(try await Heard(target))
        for (at, sounds) in [(1.52, false), (1.62, true), (2.02, true), (2.12, false)] {
            let loud = heard.loudness(channel: 0, from: at, to: at + 0.05)
            #expect(sounds ? loud > 0.25 : loud < 0.01, "at \(at) s: \(loud)")
        }
    }
}
}
