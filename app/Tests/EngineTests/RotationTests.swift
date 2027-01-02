import AVFoundation
import Testing
import TestClips
@testable import Engine

/// A clip whose file says to show it turned, as a phone held upright or upside down writes
/// it: a white square stands in the top left corner of the stored picture.
struct Turned: Sendable, CustomTestStringConvertible {
    let testDescription: String
    /// The track's transform for a stored picture of 320 x 180.
    let transform: CGAffineTransform
    /// The upright picture.
    let width: Int, height: Int
    /// The corner the square is seen in: 0 or 1 from the left, 0 or 1 from the top.
    let corner: (x: Int, y: Int)

    static let all = [
        Turned("not turned", 1, 0, 0, 1, 0, 0, 320, 180, (0, 0)),
        Turned("90 degrees", 0, 1, -1, 0, 180, 0, 180, 320, (1, 0)),
        Turned("180 degrees", -1, 0, 0, -1, 320, 180, 320, 180, (1, 1)),
        Turned("270 degrees", 0, -1, 1, 0, 0, 320, 180, 320, (0, 1)),
        // The offset says nothing about which way up: the picture is put where it belongs.
        Turned("90 degrees, no offset", 0, 1, -1, 0, 0, 0, 180, 320, (1, 0)),
        Turned("180 degrees, offset off", -1, 0, 0, -1, 500, -40, 320, 180, (1, 1)),
        Turned("mirrored", -1, 0, 0, 1, 320, 0, 320, 180, (1, 0)),
    ]

    init(_ name: String, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat,
         _ width: Int, _ height: Int, _ corner: (Int, Int)) {
        testDescription = name
        transform = CGAffineTransform(a: a, b: b, c: c, d: d, tx: x, ty: y)
        (self.width, self.height, self.corner) = (width, height, corner)
    }
}

/// A picture as RGB points, counted from the top.
private struct Seen {
    let width: Int, height: Int
    var bytes: [UInt8]

    init(_ asset: AVAsset, _ composition: AVVideoComposition? = nil, frame: Int) async throws {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 25)).image
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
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
}

private func near(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Bool {
    max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) <= 8
}

extension OneAtATime {
@MainActor struct RotationTests {
    init() { registerProfessionalFormats() }

    private func clip(_ folder: TemporaryFolder, _ turned: Turned) async throws -> Clip {
        let url = folder.url.appendingPathComponent("p.mov")
        try await TestClips.write(to: url, frames: 10, width: 320, height: 180, fps: 25,
                                  turn: turned.transform, marked: true)
        return try await openClip(url)
    }

    /// The square in its corner, the clip's colour in the other three, of the upright picture
    /// lying at `place` of what is seen; and black outside it.
    private func expectUpright(_ seen: Seen, _ place: CGRect, _ turned: Turned, graded: Bool, _ what: String) {
        // The turned look of the test swaps the channels: red takes green, green blue.
        let plain = TestClips.colour(5)
        let colour = graded ? SIMD3(plain.y, plain.z, plain.x) : plain
        for x in 0...1 {
            for y in 0...1 {
                let point = seen[Int(place.minX + place.width * (x == 0 ? 0.08 : 0.92)),
                                 Int(place.minY + place.height * (y == 0 ? 0.08 : 0.92))]
                let due = (x, y) == turned.corner ? SIMD3(255, 255, 255) : colour
                #expect(near(point, due), "\(what), corner \(x) \(y): \(point) not \(due)")
            }
        }
        if place.minX >= 4 { #expect(near(seen[1, seen.height / 2], SIMD3(0, 0, 0)), "\(what): beside it") }
        if place.minY >= 4 { #expect(near(seen[seen.width / 2, 1], SIMD3(0, 0, 0)), "\(what): above it") }
    }

    @Test(arguments: Turned.all, [false, true])
    func aClipIsShownTheWayItsFileSays(turned: Turned, graded: Bool) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let cube = try cubeFile(in: clips, "turned.cube") { SIMD3($0.y, $0.z, $0.x) }
        let looks = LookFiles(gen5: cube, arriRec709: cube)
        let clip = try await clip(clips, turned)
        #expect(clip.width == turned.width && clip.height == turned.height, "\(clip.width)x\(clip.height)")
        var colour = FilmColour()
        try colour.apply(.clip(clip.url, graded ? .log : .asRecorded))

        // The clip on its own, as the viewer shows it from the list.
        let preview = try Film.preview(of: clip, colour: colour)
        let single = try await composition(for: preview, looks: looks)
        let shown = try await Seen(single.composition, single.videoComposition, frame: 5)
        #expect(shown.width == turned.width && shown.height == turned.height, "\(shown.width)x\(shown.height)")
        expectUpright(shown, CGRect(x: 0, y: 0, width: shown.width, height: shown.height), turned,
                      graded: graded, "clip")

        // On a film of another shape, at each setting: the viewer and the export.
        for framing in Framing.allCases {
            var film = Film(rate: clip.rate, size: FrameSize(width: 384, height: 216))
            try film.apply(.append(clip, start: 0, count: 10))
            try film.apply(.framing(1, framing))
            try film.apply(.colours(colour))
            let scale = framingScale(width: turned.width, height: turned.height, in: film.size, framing)
            let size = CGSize(width: Double(turned.width) * scale, height: Double(turned.height) * scale)
            let place = CGRect(x: (384 - size.width) / 2, y: (216 - size.height) / 2, width: size.width, height: size.height)
                .intersection(CGRect(x: 0, y: 0, width: 384, height: 216))
            let composed = try await composition(for: film, looks: looks)
            let viewer = try await Seen(composed.composition, composed.videoComposition, frame: 5)
            let target = out.url.appendingPathComponent("\(framing).mp4")

            try await export(film, to: target, looks: looks)

            let written = try await Seen(AVURLAsset(url: target), frame: 5)
            // Filling cuts the square away with the sides: then the two only have to agree.
            if framing == .fill {
                for x in stride(from: 3, to: 384, by: 19) {
                    for y in stride(from: 3, to: 216, by: 17)
                    // Away from hard borders, where H.264 mixes the halved colours.
                    where [viewer[x - 2, y], viewer[x + 2, y], viewer[x, y - 2], viewer[x, y + 2]]
                        .allSatisfy({ near($0, viewer[x, y]) }) {
                        #expect(near(viewer[x, y], written[x, y]), "fill, \(x) \(y): \(viewer[x, y]) \(written[x, y])")
                    }
                }
            } else {
                expectUpright(viewer, place, turned, graded: graded, "viewer \(framing)")
                expectUpright(written, place, turned, graded: graded, "export \(framing)")
            }
        }
    }
}
}
