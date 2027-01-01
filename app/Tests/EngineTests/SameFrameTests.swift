import AVFoundation
import Testing
import TestClips
@testable import Engine

/// A picture scaled to 48 x 27 points of colour.
private func grid(_ image: CGImage) -> [SIMD3<Int>] {
    let width = 48, height = 27
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: image.colorSpace!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return (0..<width * height).map { SIMD3(Int(pixels[$0 * 4]), Int(pixels[$0 * 4 + 1]), Int(pixels[$0 * 4 + 2])) }
}

private func generator(_ asset: AVAsset, _ composition: AVVideoComposition?) -> AVAssetImageGenerator {
    let generator = AVAssetImageGenerator(asset: asset)
    generator.videoComposition = composition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return generator
}

private func difference(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int {
    max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
}

/// Whether a neighbour of the point has another colour.
private func atBorder(_ grid: [SIMD3<Int>], _ index: Int) -> Bool {
    let x = index % 48, y = index / 48
    return [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains { x, y in
        (0..<48).contains(x) && (0..<27).contains(y) && difference(grid[y * 48 + x], grid[index]) > 30
    }
}

extension OneAtATime {
/// Invariant I2: a frame from the export is the same frame as in the viewer's composition.
struct SameFrameTests {
    init() { registerProfessionalFormats() }

    @Test func anExportedFrameIsTheViewersFrame() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // 512 x 270 is the shape of 4096 x 2160, 512 x 215 that of 4096 x 1720, 480 x 270 is 16:9.
        let full = try await generated(clips, "full.mov", width: 512, height: 270, edges: true)
        let wide = try await generated(clips, "wide.mov", width: 512, height: 215, edges: true)
        var film = Film(rate: full.rate, size: FrameSize(width: 480, height: 270))
        try film.apply(.append(full, start: 3, count: 5))
        try film.apply(.append(wide, start: 10, count: 5))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let composed = try await composition(for: film)
        let viewer = generator(composed.composition, composed.videoComposition)
        let exported = generator(AVURLAsset(url: target), nil)
        for (frame, source) in [(0, 3), (4, 7), (5, 10), (9, 14)] {
            let a = grid(try await viewer.image(at: film.rate.time(ofFrame: frame)).image)
            let b = grid(try await exported.image(at: film.rate.time(ofFrame: frame)).image)
            // The colour names the source frame, so this is that frame and no other.
            #expect(difference(b[13 * 48 + 24], TestClips.colour(source)) <= 3, "frame \(frame): \(b[13 * 48 + 24])")
            // Away from the hard borders of the picture, every point agrees. Beside a border
            // the halved colour resolution of H.264 mixes the two colours.
            let off = a.indices.filter { !atBorder(a, $0) && difference(a[$0], b[$0]) > 8 }
            #expect(off.isEmpty, "frame \(frame): \(off.count) points differ")
            #expect(a.indices.filter { atBorder(a, $0) }.count <= a.count / 3)  // two thirds are compared
        }
    }

    /// The settled rule: 4096 x 2160 fills 3840 x 2160 and loses its sides, 4096 x 1720 is
    /// shown whole with bars. Any other shape is shown whole.
    @Test func aFullClipFillsTheFrameAndAWideClipIsShownWhole() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let full = try await generated(clips, "full.mov", width: 512, height: 270, edges: true)
        let wide = try await generated(clips, "wide.mov", width: 512, height: 215, edges: true)
        var film = Film(rate: full.rate, size: FrameSize(width: 480, height: 270))
        try film.apply(.append(full, start: 0, count: 2))
        try film.apply(.append(wide, start: 0, count: 2))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let exported = generator(AVURLAsset(url: target), nil)
        let filled = grid(try await exported.image(at: film.rate.time(ofFrame: 0)).image)
        let whole = grid(try await exported.image(at: film.rate.time(ofFrame: 2)).image)
        let black = SIMD3(0, 0, 0)
        // Filled: full height, and 16 of the 32 columns of edge colour are cut on each side.
        #expect(difference(filled[0 * 48 + 24], TestClips.colour(0)) <= 8, "top \(filled[24])")
        #expect(difference(filled[13 * 48 + 0], TestClips.edge) <= 20, "left \(filled[13 * 48])")
        #expect(difference(filled[13 * 48 + 3], TestClips.colour(0)) <= 8, "left, 3 in \(filled[13 * 48 + 3])")
        // Whole: black above and below, the edge colour at its full width on the sides.
        #expect(difference(whole[24], black) <= 8, "bar \(whole[24])")
        #expect(difference(whole[26 * 48 + 24], black) <= 8, "bar \(whole[26 * 48 + 24])")
        #expect(difference(whole[13 * 48 + 2], TestClips.edge) <= 20, "left \(whole[13 * 48 + 2])")
        #expect(difference(whole[13 * 48 + 5], TestClips.colour(0)) <= 8, "left, 5 in \(whole[13 * 48 + 5])")
    }

    /// With looks the viewer and the export draw through one compositor: the same frames, and
    /// the colours are those of the LUTs, on the log clip only. The bars stay black.
    @Test func withLooksAnExportedFrameIsTheViewersFrame() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        // A base look that turns the colours round, and a creative LUT that inverts them.
        let base = try cubeFile(in: clips, "base.cube") { SIMD3($0.y, $0.z, $0.x) }
        let creative = try cubeFile(in: clips, "creative.cube") { SIMD3(repeating: 1) - $0 }
        let looks = LookFiles(gen5: base, arriRec709: base)
        let log = try await generated(clips, "log.mov", width: 512, height: 215, edges: true)
        let plain = try await generated(clips, "plain.mov", width: 512, height: 270, edges: true)
        var film = Film(rate: log.rate, size: FrameSize(width: 480, height: 270))
        try film.apply(.append(log, start: 3, count: 4))
        try film.apply(.append(plain, start: 10, count: 4))
        try film.apply(.colour(.clip(log.url, .log)))
        try film.apply(.colour(.creative(creative)))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target, looks: looks)

        let composed = try await composition(for: film, looks: looks)
        let viewer = generator(composed.composition, composed.videoComposition)
        let exported = generator(AVURLAsset(url: target), nil)
        for (frame, source, graded) in [(0, 3, true), (3, 6, true), (4, 10, false), (7, 13, false)] {
            let a = grid(try await viewer.image(at: film.rate.time(ofFrame: frame)).image)
            let b = grid(try await exported.image(at: film.rate.time(ofFrame: frame)).image)
            let recorded = TestClips.colour(source)
            // Turned round, then inverted; the plain clip is as recorded.
            let expected = graded
                ? SIMD3(255 - recorded.y, 255 - recorded.z, 255 - recorded.x) : recorded
            #expect(difference(a[13 * 48 + 24], expected) <= 4, "viewer \(frame): \(a[13 * 48 + 24]) not \(expected)")
            #expect(difference(b[13 * 48 + 24], expected) <= 4, "export \(frame): \(b[13 * 48 + 24]) not \(expected)")
            let off = a.indices.filter { !atBorder(a, $0) && difference(a[$0], b[$0]) > 8 }
            #expect(off.isEmpty, "frame \(frame): \(off.count) points differ")
            if graded { #expect(difference(a[24], SIMD3(0, 0, 0)) <= 2, "bar \(a[24])") }
        }
    }

    /// Sizes and frame rates mixed: one composition plays and exports them (invariant I2).
    @Test func mixedSizesAndRatesExportTheViewersFrames() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let camera = try await generated(clips, "camera.mov", width: 512, height: 270, frames: 25, fps: 25,
                                         edges: true)
        let recording = try await generated(clips, "screen.mov", width: 344, height: 144, frames: 60, fps: 60,
                                            edges: true)
        var film = Film(rate: camera.rate, size: FrameSize(width: 480, height: 270))
        try film.apply(.append(camera, start: 3, count: 5))
        try film.apply(.append(recording, start: 10, count: 5))
        try film.apply(.append(recording, start: 10, count: 5))
        try film.apply(.framing(3, .fill))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target)

        let composed = try await composition(for: film)
        let viewer = generator(composed.composition, composed.videoComposition)
        let exported = generator(AVURLAsset(url: target), nil)
        // Film frame 10 + k of the recording is (10 + k) / 25 s into it: frame 24, then 31.
        for (frame, source) in [(0, 3), (4, 7), (5, 24), (8, 31), (10, 24), (13, 31)] {
            let a = grid(try await viewer.image(at: film.rate.time(ofFrame: frame)).image)
            let b = grid(try await exported.image(at: film.rate.time(ofFrame: frame)).image)
            #expect(difference(b[13 * 48 + 24], TestClips.colour(source)) <= 3, "frame \(frame): \(b[13 * 48 + 24])")
            let off = a.indices.filter { !atBorder(a, $0) && difference(a[$0], b[$0]) > 8 }
            #expect(off.isEmpty, "frame \(frame): \(off.count) points differ")
        }
    }

    @Test func onlyTheSettledShapeFillsTheFrame() {
        let new = FrameSize(width: 3840, height: 2160)
        #expect(fills(width: 4096, height: 2160, in: new))
        #expect(fills(width: 4096, height: 2160, in: FrameSize(width: 1920, height: 1080)))
        #expect(!fills(width: 4096, height: 1720, in: new))
        #expect(!fills(width: 3440, height: 1440, in: new))
        #expect(!fills(width: 1920, height: 1080, in: new))
        #expect(!fills(width: 1080, height: 1920, in: new))
        #expect(!fills(width: 4096, height: 2160, in: FrameSize(width: 1080, height: 1920)))
        #expect(!fills(width: 3840, height: 2160, in: FrameSize(width: 4096, height: 2160)))
    }
}
}
