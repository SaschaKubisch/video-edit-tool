import AVFoundation
import CryptoKit
import Testing
import TestClips
@testable import Engine

/// Invariant I1: the app never writes, renames or deletes an original recording, and never
/// writes into a folder that holds originals. Checked on generated files in a temporary folder.
struct OriginalsTests {
    init() { registerProfessionalFormats() }

    /// Everything about the folder and each file in it that a write would change.
    private func state(of folder: URL) throws -> [String] {
        let files = FileManager.default
        func line(_ path: String, _ name: String) throws -> String {
            let attributes = try files.attributesOfItem(atPath: path)
            let changed = attributes[.modificationDate] as? Date
            let digest = (try? Data(contentsOf: URL(fileURLWithPath: path)))
                .map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "-"
            return "\(name) \(attributes[.size] ?? 0) \(changed?.timeIntervalSinceReferenceDate ?? 0) \(digest)"
        }
        let names = try files.contentsOfDirectory(atPath: folder.path).sorted()
        return try [line(folder.path, ".")] + names.map { try line(folder.appendingPathComponent($0).path, $0) }
    }

    /// Two readable clips and two files that do not open.
    private func originals() async throws -> TemporaryFolder {
        let folder = try TemporaryFolder()
        try await TestClips.write(to: folder.url.appendingPathComponent("a.mov"), frames: 24, width: 320, height: 180, fps: 24)
        try await TestClips.write(to: folder.url.appendingPathComponent("b.mp4"), frames: 24, width: 640, height: 360, fps: 24)
        for name in ["broken.braw", "broken.mov"] {
            try Data("not a video".utf8).write(to: folder.url.appendingPathComponent(name))
        }
        return folder
    }

    @Test func readingAFolderChangesNothingInIt() async throws {
        let folder = try await originals()
        let before = try state(of: folder.url)

        let entries = try await readFolder(folder.url)
        _ = await detectBrawExtensionProblem(entries)

        #expect(entries.count == 4)
        #expect(try state(of: folder.url) == before)
    }

    /// Building and playing the composition of each clip, and reading its frames, too.
    @Test func playingAClipChangesNothingInItsFolder() async throws {
        let folder = try await originals()
        let before = try state(of: folder.url)

        for clip in try await readFolder(folder.url).compactMap(\.clip) {
            let composed = try await composition(for: try Film.preview(of: clip))
            let reader = try AVAssetReader(asset: composed.composition)
            let track = try #require(try await composed.composition.loadTracks(withMediaType: .video).first)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            #expect(reader.startReading())
            nonisolated(unsafe) let reading = (reader, output)  // used by one thread at a time
            let samples = try await onOwnThread {
                var samples = 0
                while reading.1.copyNextSampleBuffer() != nil { samples += 1 }
                return samples
            }
            #expect(samples > 0 && reader.status == .completed)
        }

        #expect(try state(of: folder.url) == before)
    }
}
