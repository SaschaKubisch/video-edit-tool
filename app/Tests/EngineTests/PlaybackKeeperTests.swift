import AVFoundation
import Testing
import TestClips
@testable import Engine

/// A player on a generated clip of `seconds`, kept by a keeper, without a window.
@MainActor private struct Kept {
    let player = AVPlayer()
    let keeper: PlaybackKeeper
    let item: AVPlayerItem

    init(_ folder: TemporaryFolder, seconds: Int) async throws {
        let clip = try await generated(folder, "a.mov", width: 160, height: 90, frames: seconds * 24)
        item = AVPlayerItem(url: clip.url)
        keeper = PlaybackKeeper(player)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        keeper.attach(item, rate: clip.rate)
        player.replaceCurrentItem(with: item)
        _ = try await until(20) { item.status == .readyToPlay }
    }

    var time: Double { player.currentTime().seconds }

    func until(_ seconds: Double, _ done: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done() {
            if ContinuousClock.now > end { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    func wait(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
}

extension OneAtATime {
struct PlaybackKeeperTests {
    @MainActor @Test func aPauseTheUserDidNotAskForIsFollowedByPlayingOn() async throws {
        let folder = try TemporaryFolder()
        let film = try await Kept(folder, seconds: 20)
        film.keeper.play()
        #expect(try await film.until(20) { film.time > 1 })

        // As something other than the app's button did it (ticket 0032).
        film.player.pause()
        let stoodAt = film.time

        #expect(try await film.until(20) { film.time > stoodAt + 1 }, "stood at \(film.time)")
        #expect(film.keeper.recoveries >= 1 && film.keeper.wanted)
        film.keeper.pause()
    }
}
}
