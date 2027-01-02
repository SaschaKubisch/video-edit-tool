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

    @MainActor @Test func aPauseByTheUserStaysAPause() async throws {
        let folder = try TemporaryFolder()
        let film = try await Kept(folder, seconds: 20)
        film.keeper.play()
        #expect(try await film.until(20) { film.time > 1 })

        film.keeper.pause()
        let stoodAt = film.time
        try await film.wait(6)

        #expect(film.player.rate == 0 && film.time < stoodAt + 0.5)
        #expect(film.keeper.recoveries == 0 && !film.keeper.wanted)
    }

    /// A key in the player's view: the player is worked itself and the keeper is told.
    @MainActor @Test func aPauseByAKeyInThePlayerViewStaysAPause() async throws {
        let folder = try TemporaryFolder()
        let film = try await Kept(folder, seconds: 20)
        film.keeper.play()
        #expect(try await film.until(20) { film.time > 1 })

        film.player.pause()
        film.keeper.adopt()
        try await film.wait(3)

        #expect(film.player.rate == 0 && film.keeper.recoveries == 0 && !film.keeper.wanted)
        film.player.play()
        film.keeper.adopt()
        #expect(film.keeper.wanted)
        film.keeper.pause()
    }

    @MainActor @Test func theEndOfTheFilmStartsNoRecovery() async throws {
        let folder = try TemporaryFolder()
        let film = try await Kept(folder, seconds: 2)
        var changes = 0
        film.keeper.changed = { changes += 1 }

        film.keeper.play()
        #expect(try await film.until(20) { !film.keeper.wanted })
        try await film.wait(2)

        #expect(changes == 1 && film.keeper.recoveries == 0 && film.player.rate == 0)
        #expect(film.time > 1.9)
    }

    @MainActor @Test func aPlayerThatIsBeingPreparedStartsNoRecovery() async throws {
        let folder = try TemporaryFolder()
        let film = try await Kept(folder, seconds: 20)
        var preparing = true
        film.keeper.busy = { preparing }
        film.keeper.play()
        #expect(try await film.until(20) { film.time > 1 })
        film.player.pause()
        try await film.wait(4)

        #expect(film.player.rate == 0 && film.keeper.recoveries == 0)
        preparing = false
        #expect(try await film.until(20) { film.keeper.recoveries == 1 })
        film.keeper.pause()
    }
}
}
