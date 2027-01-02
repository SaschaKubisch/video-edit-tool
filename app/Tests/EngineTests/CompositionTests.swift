import AVFoundation
import Testing
import TestClips
@testable import Engine

/// The picture of frame `frame` of the composition: the centre pixel and the size.
private func picture(_ composed: FilmComposition, frame: Int, rate: FrameRate) async throws -> (SIMD3<Int>, Int, Int) {
    let generator = AVAssetImageGenerator(asset: composed.composition)
    generator.videoComposition = composed.videoComposition
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let image = try await generator.image(at: rate.time(ofFrame: frame)).image
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
    return (SIMD3(Int(pixel[0]), Int(pixel[1]), Int(pixel[2])), image.width, image.height)
}

private func near(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Bool {
    abs(a.x - b.x) <= 3 && abs(a.y - b.y) <= 3 && abs(a.z - b.z) <= 3
}

struct CompositionTests {
    init() { registerProfessionalFormats() }

    private func clip(_ folder: TemporaryFolder, _ name: String, width: Int, height: Int, frames: Int = 24) async throws -> Clip {
        let url = folder.url.appendingPathComponent(name)
        try await TestClips.write(to: url, frames: frames, width: width, height: height, fps: 24)
        return try await openClip(url)
    }

    @Test func thePreviewOfAClipShowsEachFrameInItsOwnSize() async throws {
        let folder = try TemporaryFolder()
        let a = try await clip(folder, "a.mov", width: 320, height: 180)

        let film = try Film.preview(of: a)
        let composed = try await composition(for: film)

        #expect(film.size == FrameSize(width: 320, height: 180) && film.frameCount == 24)
        #expect(composed.duration == CMTime(value: 24, timescale: 24))
        #expect(composed.videoComposition == nil)
        for frame in [0, 17, 23] {
            let (colour, width, height) = try await picture(composed, frame: frame, rate: a.rate)
            #expect(near(colour, TestClips.colour(frame)), "frame \(frame): \(colour)")
            #expect(width == 320 && height == 180)
        }
    }

    @Test func clipsOfAnotherSizeAreFittedIntoTheFilm() async throws {
        let folder = try TemporaryFolder()
        let wide = try await clip(folder, "wide.mov", width: 640, height: 240)
        var film = Film(rate: wide.rate)
        #expect(film.size == FrameSize(width: 3840, height: 2160))
        try film.apply(.setSize(FrameSize(width: 320, height: 180)))
        try film.apply(.append(wide, start: 10, count: 5))

        let composed = try await composition(for: film)

        #expect(composed.duration == CMTime(value: 5, timescale: 24))
        let (colour, width, height) = try await picture(composed, frame: 2, rate: wide.rate)
        #expect(width == 320 && height == 180)
        #expect(near(colour, TestClips.colour(12)), "\(colour)")
        let fit = try #require(composed.videoComposition)
        #expect(fit.renderSize == CGSize(width: 320, height: 180))
    }

    @Test func anEditThatDoesNotFitIsRefusedAndChangesNothing() async throws {
        let folder = try TemporaryFolder()
        let a = try await clip(folder, "a.mov", width: 320, height: 180)
        var film = Film(rate: FrameRate(30, 1))
        // 24 frames at 24 fps are 30 film frames at 30: one more is past the end.
        #expect(throws: (any Error).self) { try film.apply(.append(a, start: 0, count: 31)) }
        film = Film(rate: a.rate)
        #expect(throws: (any Error).self) { try film.apply(.append(a, start: 20, count: 10)) }  // past the end
        #expect(throws: (any Error).self) { try film.apply(.append(a, start: 0, count: 0)) }
        #expect(film.segments.isEmpty && film.clips.isEmpty)
    }
}
