import AVFoundation
import Testing
import TestClips
@testable import Engine

/// Counts the open attempts and fails the first `failures` of them.
private actor Opener {
    var attempts = 0
    let failures: Int
    init(failures: Int) { self.failures = failures }
    func open(_ url: URL) async throws -> Clip {
        attempts += 1
        if attempts <= failures { throw Failure("not ready yet") }
        return Clip(url: url, frameCount: 24, rate: FrameRate(24, 1), width: 320, height: 180, hasAudio: false)
    }
}

struct FolderTests {
    init() { registerProfessionalFormats() }

    @Test func listsClipsWithLengthSizeAndRate() async throws {
        let folder = try TemporaryFolder()
        try await TestClips.write(to: folder.url.appendingPathComponent("b.mp4"), frames: 30, width: 320, height: 240, fps: 30)
        try await TestClips.write(to: folder.url.appendingPathComponent("a.MOV"), frames: 48, width: 320, height: 180, fps: 24)
        for name in ["notes.txt", "sound.wav", "._a.mov", ".hidden.mp4"] {
            try Data("x".utf8).write(to: folder.url.appendingPathComponent(name))
        }
        try FileManager.default.createDirectory(at: folder.url.appendingPathComponent("sub.mov"), withIntermediateDirectories: false)

        let entries = try await readFolder(folder.url)

        #expect(entries.map(\.name) == ["a.MOV", "b.mp4"])
        let a = try #require(entries.first?.clip)
        #expect(a.frameCount == 48)
        #expect(a.rate == FrameRate(24, 1))
        #expect(a.width == 320 && a.height == 180)
        #expect(a.seconds == 2)
        let b = try #require(entries.last?.clip)
        #expect(b.frameCount == 30 && b.rate == FrameRate(30, 1) && b.height == 240)
    }

    @Test func unreadableClipsAreNamedWithAReason() async throws {
        let folder = try TemporaryFolder()
        try await TestClips.write(to: folder.url.appendingPathComponent("good.mov"), frames: 12, width: 320, height: 180, fps: 24)
        for name in ["broken.braw", "broken.mov", "empty.mp4"] {
            try Data((name == "empty.mp4" ? "" : "not a video").utf8).write(to: folder.url.appendingPathComponent(name))
        }

        let entries = try await readFolder(folder.url)

        #expect(entries.map(\.name) == ["broken.braw", "broken.mov", "empty.mp4", "good.mov"])
        #expect(entries.last?.clip != nil)
        for entry in entries.dropLast() {
            #expect(entry.clip == nil)
            #expect((entry.reason ?? "").count > 10, "\(entry.name) has no reason")
        }
    }

    @Test func aFailedOpenIsRetriedOnce() async throws {
        let folder = try TemporaryFolder()
        try Data("x".utf8).write(to: folder.url.appendingPathComponent("a.braw"))

        let once = Opener(failures: 1)
        let entries = try await readFolder(folder.url, open: { try await once.open($0) })
        #expect(entries.first?.clip != nil)
        let onceAttempts = await once.attempts
        #expect(onceAttempts == 2)

        let always = Opener(failures: 99)
        let failed = try await readFolder(folder.url, open: { try await always.open($0) })
        #expect(failed.first?.reason == "not ready yet")
        let alwaysAttempts = await always.attempts
        #expect(alwaysAttempts == 2)
    }

    @Test func entriesAreReportedOneByOne() async throws {
        let folder = try TemporaryFolder()
        for name in ["a.mov", "b.mov"] { try Data("x".utf8).write(to: folder.url.appendingPathComponent(name)) }
        actor Seen { var lines: [String] = []; func add(_ line: String) { lines.append(line) } }
        let seen = Seen()

        _ = try await readFolder(folder.url, onEntry: { entry, total in await seen.add("\(entry.name) of \(total)") })

        let lines = await seen.lines
        #expect(lines == ["a.mov of 2", "b.mov of 2"])
    }

    @Test func aFolderThatCannotBeReadIsAnError() async throws {
        let folder = try TemporaryFolder()
        await #expect(throws: (any Error).self) {
            try await readFolder(folder.url.appendingPathComponent("missing"))
        }
    }

    @Test func timesAreWholeFrames() {
        let ntsc = FrameRate(30000, 1001)
        #expect(ntsc.time(ofFrame: 155) == CMTime(value: 155_155, timescale: 30000))
        #expect(ntsc.frame(at: ntsc.time(ofFrame: 154)) == 154)
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 1001, timescale: 30000), nominal: 29.97) == ntsc)
        #expect(FrameRate(minimumFrameDuration: .invalid, nominal: 25) == FrameRate(25, 1))
        #expect(FrameRate(minimumFrameDuration: .invalid, nominal: 0) == nil)
        #expect(FrameRate(24, 1).timecode(ofFrame: 24 * 75 + 6) == "01:15:06")
    }

    @Test func aLimitOpensFilesSpreadOverTheFolder() async throws {
        let folder = try TemporaryFolder()
        for index in 0..<6 { try Data("x".utf8).write(to: folder.url.appendingPathComponent("\(index).mov")) }

        let entries = try await readFolder(folder.url, limit: 3)

        #expect(entries.map(\.name) == ["0.mov", "2.mov", "4.mov"])
    }

    /// The Blackmagic extension names 29.97 as its shortest frame duration, but its frames
    /// lie 1001/30000 s apart.
    @Test func roundedBroadcastRatesAreTheExactFraction() {
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 1000, timescale: 29970), nominal: 29.97)
            .map { $0.time(ofFrame: 1457) } == CMTime(value: 1_458_457, timescale: 30000))
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 100, timescale: 2398), nominal: 23.98) == FrameRate(24000, 1001))
        #expect(FrameRate(minimumFrameDuration: .invalid, nominal: 59.94) == FrameRate(60000, 1001))
        #expect(FrameRate(minimumFrameDuration: CMTime(value: 1, timescale: 24), nominal: 24) == FrameRate(24, 1))
    }

    // The Blackmagic extension: named as missing or turned off only when no .braw opens.

    private let braw = URL(fileURLWithPath: "/clips/a.braw")
    private let mov = URL(fileURLWithPath: "/clips/a.mov")
    private var clip: Clip { Clip(url: braw, frameCount: 1, rate: FrameRate(24, 1), width: 2, height: 2, hasAudio: false) }

    @Test func noProblemWithoutAFailedBraw() {
        let entries = [ClipEntry(url: mov, content: .unreadable("x")), ClipEntry(url: braw, content: .clip(clip))]
        #expect(brawExtensionProblem(entries, installed: false, referenceOpens: nil) == nil)
    }

    @Test func missingAndTurnedOffExtensionsAreToldApartAndTheSettingIsNamed() {
        let entries = [ClipEntry(url: braw, content: .unreadable("x"))]
        #expect(brawExtensionProblem(entries, installed: false, referenceOpens: nil) == .missing)
        #expect(brawExtensionProblem(entries, installed: true, referenceOpens: false) == .turnedOff)
        #expect(brawExtensionProblem(entries, installed: true, referenceOpens: nil) == .turnedOff)
        // Blackmagic's own benchmark clip opens: the file is damaged, not the setup.
        #expect(brawExtensionProblem(entries, installed: true, referenceOpens: true) == nil)
        for problem in [BrawExtensionProblem.missing, .turnedOff] {
            #expect(problem.message.contains("System Settings, General, Login Items & Extensions, Media Extensions"))
        }
        #expect(BrawExtensionProblem.missing.message.contains("Blackmagic RAW"))
    }
}
