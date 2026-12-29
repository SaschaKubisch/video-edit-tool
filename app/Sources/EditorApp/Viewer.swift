import AVFoundation
import Engine
import Observation

enum ViewerState: Equatable {
    case empty
    case opening
    case ready
    case failed(String)
}

/// Plays the chosen clip: the composition of a film that shows that one clip.
@MainActor @Observable
final class Viewer {
    private(set) var state = ViewerState.empty
    private(set) var frame = 0
    private(set) var frameCount = 0
    private(set) var rate = FrameRate(24, 1)
    private(set) var playing = false
    @ObservationIgnored let player = AVPlayer()
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The frame the scrub bar asks for while the player is still seeking to an earlier one.
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private(set) var seeking = false

    /// The smoke run uses this to hold the opening state.
    @ObservationIgnored var beforeOpening: (@MainActor () async -> Void)?

    init() {
        player.actionAtItemEnd = .pause
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.follow(time) }
        }
    }

    private func follow(_ time: CMTime) {
        playing = player.rate != 0
        if !seeking, state == .ready { frame = min(max(rate.frame(at: time), 0), max(frameCount - 1, 0)) }
    }

    func show(_ clip: Clip?) {
        opening?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        frame = 0
        frameCount = 0
        playing = false
        wanted = nil
        seeking = false
        guard let clip else {
            state = .empty
            return
        }
        state = .opening
        opening = Task {
            await beforeOpening?()
            do {
                let composed = try await composition(for: try Film.preview(of: clip))
                if Task.isCancelled { return }
                let item = composed.playerItem()
                player.replaceCurrentItem(with: item)
                while item.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
                if item.status == .failed { throw item.error ?? Failure("The clip cannot be played.") }
                rate = clip.rate
                frameCount = clip.frameCount
                state = .ready
            } catch {
                if !Task.isCancelled { state = .failed(describe(error)) }
            }
        }
    }

    func togglePlay() {
        guard state == .ready else { return }
        if player.rate != 0 {
            player.pause()
            playing = false
        } else {
            if frame >= frameCount - 1 { seek(toFrame: 0) }
            player.play()
            playing = true
        }
    }

    func seek(toFrame target: Int) {
        guard state == .ready else { return }
        frame = min(max(target, 0), frameCount - 1)
        wanted = frame
        if !seeking { seekToWanted() }
    }

    /// One seek at a time, always to the newest wish, so that dragging keeps showing pictures.
    private func seekToWanted() {
        guard let target = wanted else {
            seeking = false
            return
        }
        wanted = nil
        seeking = true
        let item = player.currentItem
        player.seek(to: rate.time(ofFrame: target), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.seekToWanted()
            }
        }
    }
}
