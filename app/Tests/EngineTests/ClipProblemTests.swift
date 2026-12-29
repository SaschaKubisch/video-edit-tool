import Foundation
import Testing
import TestClips
@testable import Engine

struct ClipProblemTests {
    init() { registerProfessionalFormats() }

    @Test func aFileThatCannotBeReadGetsOnePlainSentenceAndKeepsTheCodesAsDetail() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("broken.mov")
        try Data("not a video".utf8).write(to: url)

        let entry = await readClip(url)

        #expect(entry.reason == "The file cannot be read and may be damaged or incomplete.")
        #expect(entry.detail?.contains("AVFoundationErrorDomain") == true, "\(entry.detail ?? "none")")
    }

    @Test func aReasonTheAppKnowsStaysAsItIs() async {
        let entry = await readClip(URL(fileURLWithPath: "/clips/a.mov"), open: { _ in throw Failure("The video is empty.") })

        #expect(entry.reason == "The video is empty." && entry.detail == nil)
    }
}
