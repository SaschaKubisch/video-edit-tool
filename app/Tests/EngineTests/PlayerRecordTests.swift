import AVFoundation
import Testing
import TestClips
import os
@testable import Engine

private final class Lines: Sendable {
    private let held = OSAllocatedUnfairLock(initialState: [String]())
    var all: [String] { held.withLock { $0 } }
    func add(_ line: String) { held.withLock { $0.append(line) } }
}

extension OneAtATime {
struct PlayerRecordTests {
    @MainActor @Test func aPauseAWaitAndAStallCanBeToldApart() async throws {
        let folder = try TemporaryFolder(), lines = Lines()
        let clip = try await generated(folder, "a.mov", width: 160, height: 90)
        let player = AVPlayer()
        player.isMuted = true
        let record = PlayerRecord(player) { lines.add($0) }
        func line(with words: [String]) async throws -> Bool {
            for _ in 0..<500 {
                if lines.all.contains(where: { line in words.allSatisfy(line.contains) }) { return true }
                try await Task.sleep(for: .milliseconds(10))
            }
            return false
        }

        // Without an item the player waits.
        player.play()
        #expect(try await line(with: ["waiting", "AVPlayerWaitingWithNoItemToPlayReason"]), "\(lines.all)")

        player.pause()
        #expect(try await line(with: ["rate 0.0", "SetRateCalled", "paused"]), "\(lines.all)")

        let item = AVPlayerItem(url: clip.url)
        player.replaceCurrentItem(with: item)
        NotificationCenter.default.post(name: AVPlayerItem.playbackStalledNotification, object: item)
        #expect(try await line(with: ["stalled"]), "\(lines.all)")
        withExtendedLifetime(record) {}
    }
}
}
