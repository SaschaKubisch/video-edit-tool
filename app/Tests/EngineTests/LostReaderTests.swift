import AVFoundation
import Testing
import TestClips
@testable import Engine

/// The errors as the system gave them for a `.braw` clip that opened on the next try.
private func systemError(_ status: Int) -> NSError {
    NSError(domain: AVFoundationErrorDomain, code: -11800,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: status)])
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var made = 0
    var count: Int { lock.withLock { made } }
    func next() -> Int { lock.withLock { made += 1; return made } }
}

struct LostReaderTests {
    private func film(_ folder: TemporaryFolder) async throws -> Film {
        try Film.preview(of: try await generated(folder, "a.mov", width: 160, height: 90))
    }

    private func failing(_ calls: Calls, times: Int, with status: Int) -> ClipLoader {
        { url, withSound in
            if calls.next() <= times { throw systemError(status) }
            return try await loadClipSource(url, withSound: withSound)
        }
    }

    @Test func aClipTheReaderTurnedAwayOnceIsInTheComposition() async throws {
        let folder = try TemporaryFolder(), calls = Calls()

        let composed = try await composition(for: try await film(folder), load: failing(calls, times: 1, with: -16504))

        #expect(calls.count == 2)
        #expect(composed.duration.seconds == 1)
    }

    @Test func aReaderThatTurnsAwayTwiceIsAFailureWithItsCodes() async throws {
        let folder = try TemporaryFolder(), calls = Calls()
        let film = try await film(folder)

        let error = await #expect(throws: (any Error).self) {
            _ = try await composition(for: film, load: failing(calls, times: 9, with: -16504))
        }

        #expect(calls.count == 2)
        #expect(error.map(describe)?.contains("-16504") == true)
    }

    @Test func anyOtherErrorIsNotTriedAgain() async throws {
        let folder = try TemporaryFolder(), calls = Calls()
        let film = try await film(folder)

        await #expect(throws: (any Error).self) {
            _ = try await composition(for: film, load: failing(calls, times: 9, with: -12848))
        }

        #expect(calls.count == 1)
    }
}
