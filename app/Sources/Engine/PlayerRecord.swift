import AVFoundation
import os

/// Says in the log what the player does to its own playing: each change of its rate with the
/// reason the system gives, each wait with what it waits for, and each stall. A pause, a
/// wait and a stall are told apart by these lines (ticket 0032).
@MainActor public final class PlayerRecord {
    private var watched: [NSKeyValueObservation] = []
    /// Written only while the record is made.
    private nonisolated(unsafe) var tokens: [any NSObjectProtocol] = []

    public init(_ player: AVPlayer, say: @escaping @Sendable (String) -> Void = PlayerRecord.toLog) {
        let centre = NotificationCenter.default
        tokens.append(centre.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: nil) {
            [weak player] note in
            guard let player else { return }
            let reason = (note.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason)?.rawValue
            say("rate \(player.rate) (\(reason ?? "no reason given")), \(Self.state(of: player))")
        })
        tokens.append(centre.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) {
            [weak player] note in
            nonisolated(unsafe) let posted = note.object as? AVPlayerItem  // only compared on the main thread
            MainActor.assumeIsolated {
                guard let player, let posted, posted === player.currentItem else { return }
                let seconds = String(format: "%.2f", posted.currentTime().seconds)
                say("stalled at \(seconds) s: media did not arrive in time, \(Self.state(of: player))")
            }
        })
        watched.append(player.observe(\.timeControlStatus) { player, _ in say(Self.state(of: player)) })
    }

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    private nonisolated static func state(of player: AVPlayer) -> String {
        switch player.timeControlStatus {
        case .paused: "paused"
        case .playing: "playing"
        case .waitingToPlayAtSpecifiedRate: "waiting: \(player.reasonForWaitingToPlay?.rawValue ?? "no reason given")"
        @unknown default: "in a state this app does not know"
        }
    }

    public nonisolated static let toLog: @Sendable (String) -> Void = { line in
        Logger(subsystem: "local.video-edit", category: "player").notice("\(line, privacy: .public)")
        FileHandle.standardError.write(Data("player: \(line)\n".utf8))
    }
}
