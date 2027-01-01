import AVFoundation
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

    /// The clip list and the film only hold clips that were read, so the system's refusal
    /// to open one later says nothing about the file's health.
    @Test func aClipThatWasReadBeforeIsNotCalledDamaged() {
        let under = NSError(domain: NSOSStatusErrorDomain, code: -12785,
                            userInfo: [NSUnderlyingErrorKey: NSError(domain: "Deeper", code: 7)])
        let error = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: under])

        let problem = clipProblem(error, readBefore: true)

        #expect(problem.reason == "The file was read before but did not open this time.")
        #expect(problem.detail?.contains("AVFoundationErrorDomain -11800, NSOSStatusErrorDomain -12785, Deeper 7") == true,
                "\(problem.detail ?? "none")")
        #expect(clipProblem(Failure("The video is empty."), readBefore: true).reason == "The video is empty.")
    }
}
