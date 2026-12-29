import AVFoundation
import Testing
import TestClips
@testable import Engine

struct SkeletonTests {
    /// The generator carried over from the braw test writes a clip that AVFoundation opens.
    @Test func generatedClipOpens() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("a.mov")
        try await TestClips.write(to: url, frames: 12, width: 320, height: 180, fps: 24)
        registerProfessionalFormats()
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 0.5) < 0.001)
    }
}
