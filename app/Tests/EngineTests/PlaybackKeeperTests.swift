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
        try await self.init(AVPlayerItem(url: clip.url), rate: clip.rate)
    }

    /// A film as the viewer plays it: its composition, fitted to a viewer of half its size.
    init(_ film: Film, looks: LookFiles = .installed) async throws {
        let composed = try await composition(for: film, looks: looks)
        let half = CGSize(width: film.size.width / 2, height: film.size.height / 2)
        try await self.init(composed.playerItem(fitting: half), rate: film.rate)
    }

    init(_ item: AVPlayerItem, rate: FrameRate) async throws {
        self.item = item
        keeper = PlaybackKeeper(player)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        keeper.attach(item, rate: rate)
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

    // MARK: - A picture that stands is not a stop

    /// Played from the start to the end of the film, nothing is to be done about it.
    @MainActor private func expectPlaysThrough(_ film: Kept) async throws {
        var gaveUp = false
        film.keeper.gaveUp = { gaveUp = true }
        film.keeper.play()
        let ended = try await film.until(60) { !film.keeper.wanted }
        #expect(ended && !gaveUp, "ended \(ended), gave up \(gaveUp), at \(film.time)")
        #expect(film.keeper.recoveries == 0, "\(film.keeper.recoveries) recoveries")
        #expect((film.item.duration.seconds - film.time) < 0.1, "at \(film.time)")
        film.keeper.pause()
    }

    /// As a screen recorder writes: 60 a second while something moves, nothing while it does
    /// not. Here 2 s move, the picture stands for 14 s, and 2 s move again.
    private func standingRecording(_ folder: TemporaryFolder) async throws -> Clip {
        let url = folder.url.appendingPathComponent("screen.mp4")
        let times = (Array(0..<120) + Array(960..<1080)).map { CMTime(value: CMTimeValue($0), timescale: 60) }
        try await TestClips.write(to: url, frames: times.count, width: 320, height: 180, fps: 60,
                                  times: times, end: CMTime(value: 1080, timescale: 60), numbered: true)
        let clip = try await openClip(url)
        #expect(clip.variable && clip.frameCount == 1080, "\(clip.variable) \(clip.frameCount)")
        return clip
    }

    @MainActor @Test func aStandingRecordingAloneIsNoStop() async throws {
        let folder = try TemporaryFolder()
        let clip = try await standingRecording(folder)
        try await expectPlaysThrough(try await Kept(Film.preview(of: clip)))
    }

    @MainActor @Test func aStandingRecordingOnATimelineIsNoStop() async throws {
        let folder = try TemporaryFolder()
        let clip = try await standingRecording(folder)
        let other = try await generated(folder, "b.mov", width: 320, height: 180, frames: 50, fps: 25)
        var film = Film(rate: FrameRate(25, 1), size: FrameSize(width: 320, height: 180))
        try film.apply(.append(other, start: 0, count: 50))
        try film.apply(.append(clip, start: 0, count: clip.frames(at: film.rate)))
        try await expectPlaysThrough(try await Kept(film))
    }

    /// A look on another clip sends the whole film through the app's own compositor.
    @MainActor @Test func aStandingRecordingBesideALookIsNoStop() async throws {
        let folder = try TemporaryFolder()
        let clip = try await standingRecording(folder)
        let log = try await generated(folder, "log.mov", width: 320, height: 180, frames: 50, fps: 25)
        let cube = try cubeFile(in: folder, "turned.cube") { SIMD3($0.y, $0.z, $0.x) }
        let looks = LookFiles(gen5: cube, arriRec709: cube)
        var film = Film(rate: FrameRate(25, 1), size: FrameSize(width: 320, height: 180))
        try film.apply(.append(log, start: 0, count: 50))
        try film.apply(.append(clip, start: 0, count: clip.frames(at: film.rate)))
        try film.apply(.colour(.clip(log.url, .log)))
        let composed = try await composition(for: film, looks: looks)
        #expect(composed.videoComposition?.customVideoCompositorClass != nil)
        try await expectPlaysThrough(try await Kept(film, looks: looks))
    }

    /// A constant rate and one picture for 14 s, as H.264 holds a still screen.
    @MainActor @Test func aClipOfOneStillPictureIsNoStop() async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("still.mp4")
        try await TestClips.write(to: url, frames: 14 * 24, width: 320, height: 180, fps: 24, still: true)
        let clip = try await openClip(url)
        #expect(!clip.variable)
        try await expectPlaysThrough(try await Kept(AVPlayerItem(url: url), rate: clip.rate))
    }
}
}
