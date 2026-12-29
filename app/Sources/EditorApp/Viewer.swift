import AVFoundation
import Engine
import Observation

enum ViewerState: Equatable {
    case empty
    case opening
    case ready
    case failed(String)
}

/// Plays the film, or the chosen clip as a film that shows that one clip.
@MainActor @Observable
final class Viewer {
    private(set) var state = ViewerState.empty
    private(set) var frame = 0
    private(set) var frameCount = 0
    private(set) var rate = FrameRate(24, 1)
    private(set) var playing = false
    /// The film in the viewer, nil when the viewer shows a single clip or nothing.
    private(set) var film: Film?
    /// The system's message and codes behind a failed state.
    private(set) var failureDetail: String?
    @ObservationIgnored let player = AVPlayer()
    /// The size of the picture area in pixels; the film is rendered no larger than this.
    @ObservationIgnored var viewSize: CGSize? {
        didSet {
            guard viewSize != oldValue, let composed, let item = player.currentItem else { return }
            item.videoComposition = composed.videoComposition(fitting: viewSize)
        }
    }
    @ObservationIgnored private(set) var composed: FilmComposition?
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
        reset()
        guard let clip else { return }
        load(at: 0) { try Film.preview(of: clip) }
    }

    func show(film: Film, at frame: Int) {
        reset()
        self.film = film
        load(at: frame) { film }
    }

    private func reset() {
        opening?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        film = nil
        composed = nil
        failureDetail = nil
        frame = 0
        frameCount = 0
        playing = false
        wanted = nil
        seeking = false
        state = .empty
    }

    private func load(at start: Int, _ making: @escaping @MainActor () throws -> Film) {
        state = .opening
        frame = start
        opening = Task {
            await beforeOpening?()
            do {
                let shown = try making()
                let composed = try await composition(for: shown)
                if Task.isCancelled { return }
                self.composed = composed
                let item = composed.playerItem(fitting: viewSize)
                player.replaceCurrentItem(with: item)
                while item.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
                if item.status == .failed { throw item.error ?? Failure("The clip cannot be played.") }
                let asked = frame
                rate = shown.rate
                frameCount = shown.frameCount
                state = .ready
                if asked > 0 { seek(toFrame: asked) }
            } catch {
                if Task.isCancelled { return }
                let problem = clipProblem(error)
                failureDetail = problem.detail
                state = .failed(problem.reason)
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
        // While the film is still opening, the newest wish is kept for when it is ready.
        if state == .opening { frame = max(target, 0) }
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
