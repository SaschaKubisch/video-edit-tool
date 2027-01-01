import AVFoundation
import Testing
import TestClips
import os
@testable import Engine

/// The system's composition reader sometimes hands the export no sample at all for one frame:
/// it does not even ask for it to be composed. The tests make it happen by leaving samples out.
extension OneAtATime {
struct ExportRereadTests {
    init() { registerProfessionalFormats() }

    /// Which source frame each frame of the file shows: the red level names it.
    private func shown(_ url: URL, _ rate: FrameRate, _ count: Int) async throws -> [Int] {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var frames: [Int] = []
        for frame in 0..<count {
            let image = try await generator.image(at: rate.time(ofFrame: frame)).image
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                          space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    .draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            frames.append((Int(pixel[0]) - 30 + 2) / 4)
        }
        return frames
    }

    @Test(arguments: [[22], [0], [47], [5, 6, 30]])
    func aFrameTheReaderLeftOutIsReadAgainIntoItsPlace(lost: [Int]) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try Film.preview(of: try await generated(clips, "a.mov", width: 160, height: 90, frames: 48))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target, leavingOut: { frame, again in !again && lost.contains(frame) })

        #expect(try await Written(target).frames == 48)
        #expect(try await shown(target, film.rate, 48) == Array(0..<48))
    }

    /// A long gap does not come into memory whole: at most 30 frames are read again before
    /// the writer has taken them.
    @Test func aLongStretchIsReadAgainAFewFramesAtATime() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try Film.preview(of: try await generated(clips, "a.mov", width: 160, height: 90, frames: 48))
        let target = out.url.appendingPathComponent("film.mp4")
        // The frames of second reads since the writer last took one, and the most there were.
        let held = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))

        try await export(film, to: target, progress: { _ in held.withLock { $0.now = 0 } }, leavingOut: { frame, again in
            if again {
                held.withLock { ($0.now, $0.most) = ($0.now + 1, max($0.most, $0.now + 1)) }
                return false
            }
            return (1..<41).contains(frame)
        })

        let most = held.withLock { $0.most }
        #expect(most > 0 && most <= 30, "\(most) frames held at once")
        #expect(try await Written(target).frames == 48)
        #expect(try await shown(target, film.rate, 48) == Array(0..<48))
    }

    @Test func aFrameThatDoesNotComeTheSecondTimeStopsTheExport() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try Film.preview(of: try await generated(clips, "a.mov", width: 160, height: 90, frames: 48))
        let target = out.url.appendingPathComponent("film.mp4")

        let error = await #expect(throws: (any Error).self) {
            try await export(film, to: target, leavingOut: { frame, _ in frame == 22 })
        }

        #expect(error.map(describe)?.hasPrefix("The export has 47 frames, the film 48. Frame 22 is missing") == true,
                "\(error.map(describe) ?? "none")")
        #expect(try tree(out.url).isEmpty)
    }
}
}
