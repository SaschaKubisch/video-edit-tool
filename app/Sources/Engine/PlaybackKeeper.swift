import AVFoundation
import os

/// Keeps a player playing for as long as the film is meant to play: it watches what the
/// player shows, asks `StallWatch` what to do, and does it. A pause through `pause()` or
/// `adopt()` is the user's and stays one; a pause that came any other way is not.
@MainActor public final class PlaybackKeeper {
    private var watch = StallWatch()
    private let player: AVPlayer
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var rate = FrameRate(24, 1)
    private var looking: Task<Void, Never>?
    /// How often the film was set going again, over the life of the player.
    public private(set) var recoveries = 0
    /// Called when the keeper itself changes whether the film is meant to play.
    public var changed: () -> Void = {}
    /// Whether the film is being opened or a seek is under way.
    public var busy: () -> Bool = { false }
    /// Called when the film stood and could not be set going; the player is paused then.
    public var gaveUp: () -> Void = {}

    public init(_ player: AVPlayer) { self.player = player }

    /// Whether the film is meant to play.
    public var wanted: Bool { watch.wanted }

    /// The item the player is about to play. Its pictures are looked at, not taken away.
    public func attach(_ item: AVPlayerItem, rate: FrameRate) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(output)
        (self.item, self.output, self.rate) = (item, output, rate)
    }

    public func play() {
        meant(true)
        player.play()
    }

    /// The user went to another place in the film.
    public func moved() { watch.moved(at: Self.now) }

    public func pause() {
        meant(false)
        player.pause()
    }

    /// The user worked the player itself, by a key in its view: what it does now is the wish.
    public func adopt() {
        let playing = player.rate > 0
        if playing != watch.wanted { meant(playing) }
    }

    private static var now: Double { CACurrentMediaTime() }

    private func meant(_ play: Bool) {
        looking?.cancel()
        looking = nil
        guard play else { return watch.pause() }
        watch.play(at: Self.now)
        looking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                // A viewer that is gone takes its keeper with it.
                guard !Task.isCancelled, let self else { return }
                self.look()
            }
        }
    }

    private func look() {
        guard watch.wanted, let item, let output, player.currentItem === item else { return }
        let preparing = busy() || item.status != .readyToPlay
        if preparing, watch.hold(at: Self.now) { return }
        // A composition gives a new picture for every film frame, also while the clip's own
        // picture stands, as in a screen recording. Only a player that stands gives none.
        // CACurrentMediaTime, the time used here, does not run while the Mac sleeps.
        var picture: Int?
        var shown = CMTime.invalid
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        if output.hasNewPixelBuffer(forItemTime: time),
           output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) != nil, shown.isNumeric {
            picture = rate.frame(at: shown)
        }
        let state: PlayerState = switch player.timeControlStatus {
        case .paused: .paused
        case .waitingToPlayAtSpecifiedRate: .waiting
        default: .playing
        }
        let at = item.currentTime()
        let action = watch.tick(at: Self.now, state, picture: picture, position: rate.frame(at: at),
                                second: Int(rate.perSecond.rounded()),
                                atEnd: item.duration.isNumeric && (item.duration - at).seconds < 0.5 / rate.perSecond)
        switch action {
        case .none:
            break
        case .goOn(let stop):
            recoveries += 1
            say("recovery \(recoveries): the film stood at \(seconds(at)) s (\(stop.rawValue)); going on from there")
            player.pause()
            player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
            player.play()
        case .giveUp(let stop):
            say("gave up: the film stood at \(seconds(at)) s (\(stop.rawValue)) and did not go on")
            player.pause()
            looking?.cancel()
            gaveUp()
            changed()
        case .ended:
            looking?.cancel()
            changed()
        }
    }

    private func seconds(_ time: CMTime) -> String { String(format: "%.2f", time.seconds) }

    private func say(_ line: String) { PlayerRecord.toLog(line) }
}
