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
    /// How far the sound levels of what is shown are measured, nil when nothing is.
    private(set) var measuring: Double?
    /// Why they could not be measured; the sound then plays as recorded.
    private(set) var levelsProblem: String?
    /// Why the film does not reach its target loudness, once all is measured.
    private(set) var levelsShort: String?
    /// The gains the player's item has now.
    @ObservationIgnored private(set) var mix: SoundMix?
    @ObservationIgnored private var levelling: Task<Void, Never>?
    /// The smoke run uses this to hold the measuring state.
    @ObservationIgnored var beforeMeasuring: (@MainActor () async -> Void)?
    /// The system's message and codes behind a failed state.
    private(set) var failureDetail: String?
    /// The recording a single clip plays with, nil for its camera sound.
    @ObservationIgnored private(set) var sound: UsedSound?
    /// The looks a single clip is shown with.
    @ObservationIgnored private(set) var colour = FilmColour()
    @ObservationIgnored let player = AVPlayer()
    /// Why the player pauses, waits or stalls, for the log and the playback check.
    @ObservationIgnored private var record: PlayerRecord?
    /// Keeps the film playing while it is meant to play.
    @ObservationIgnored private let keeper: PlaybackKeeper
    /// Why playback stopped without being asked to, until it is played or moved again.
    private(set) var stopped: String?
    /// How often a film that stood was set going again, for the playback check.
    var recoveries: Int { keeper.recoveries }
    /// The size of the picture area in pixels; the film is rendered no larger than this.
    @ObservationIgnored var viewSize: CGSize? {
        didSet {
            if viewSize != oldValue { refit() }
        }
    }

    /// The film at the size of the picture area. While it plays it keeps the size it has.
    private func refit() {
        guard !keeper.wanted, let composed, let item = player.currentItem else { return }
        composed.refit(item, of: player, to: viewSize)
    }
    @ObservationIgnored private(set) var composed: FilmComposition?
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The frame the scrub bar asks for while the player is still seeking to an earlier one.
    @ObservationIgnored private var wanted: Int?
    @ObservationIgnored private(set) var seeking = false

    /// The smoke run uses this to hold the opening state.
    @ObservationIgnored var beforeOpening: (@MainActor () async -> Void)?

    init() {
        keeper = PlaybackKeeper(player)
        keeper.busy = { [weak self] in
            guard let self else { return false }
            return self.state != .ready || self.seeking
        }
        keeper.changed = { [weak self] in self?.settle() }
        keeper.gaveUp = { [weak self] in
            self?.stopped = "The film stopped and could not go on by itself. "
                + "Press play to try again, and close other busy programs if it stops again."
        }
        player.actionAtItemEnd = .pause
        record = PlayerRecord(player)
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.follow(time) }
        }
    }

    /// The play button's look and the picture's size, after playing or stopping.
    private func settle() {
        playing = keeper.wanted || player.rate != 0
        if !playing { refit() }
    }

    /// A key reached the player's own view, which plays and pauses by itself: the user's wish.
    func keyed() {
        keeper.adopt()
        if keeper.wanted { stopped = nil }
        settle()
    }

    private func follow(_ time: CMTime) {
        if player.rate > 0, !keeper.wanted { keeper.adopt() }
        settle()
        if !seeking, state == .ready { frame = min(max(rate.frame(at: time), 0), max(frameCount - 1, 0)) }
    }

    func show(_ clip: Clip?, sounds: SoundBook = SoundBook(), colour: FilmColour = FilmColour(), at frame: Int = 0) {
        reset()
        guard let clip else { return }
        sound = sounds.used(for: clip.url)
        self.colour = colour
        load(at: frame) { try await Self.composed(Film.preview(of: clip, sounds: sounds, colour: colour)) }
    }

    func show(film: Film, at frame: Int) {
        reset()
        self.film = film
        load(at: frame) { try await Self.composed(film) }
    }

    /// For the playback measurement: a composition that no film describes.
    func show(measured: FilmComposition, rate: FrameRate, frameCount: Int) {
        reset()
        load(at: 0) { (measured, rate, frameCount) }
    }

    private func reset() {
        opening?.cancel()
        levelling?.cancel()
        measuring = nil
        levelsProblem = nil
        levelsShort = nil
        mix = nil
        keeper.pause()
        stopped = nil
        player.replaceCurrentItem(with: nil)
        film = nil
        sound = nil
        composed = nil
        failureDetail = nil
        frame = 0
        frameCount = 0
        playing = false
        wanted = nil
        seeking = false
        state = .empty
    }

    private static func composed(_ film: Film) async throws -> (FilmComposition, FrameRate, Int) {
        (try await composition(for: film), film.rate, film.frameCount)
    }

    private func load(at start: Int, _ making: @escaping @MainActor () async throws -> (FilmComposition, FrameRate, Int)) {
        state = .opening
        frame = start
        opening = Task {
            await beforeOpening?()
            do {
                let (composed, shownRate, count) = try await making()
                if Task.isCancelled { return }
                self.composed = composed
                // What is measured already counts at once; the rest is measured while it plays.
                let mix = await SoundMeter.shared.mix(for: composed.sound)
                if Task.isCancelled { return }
                self.mix = mix
                levelsShort = film == nil ? nil : mix.shortfall
                let item = composed.playerItem(fitting: viewSize, mix: mix)
                keeper.attach(item, rate: shownRate)
                player.replaceCurrentItem(with: item)
                while item.status == .unknown { try await Task.sleep(for: .milliseconds(10)) }
                if item.status == .failed { throw item.error ?? Failure("The clip cannot be played.") }
                let asked = frame
                rate = shownRate
                frameCount = count
                state = .ready
                if asked > 0 { seek(toFrame: asked) }
                if !mix.complete { level(composed, item) }
            } catch {
                if Task.isCancelled { return }
                // Only clips that were read once get here.
                let problem = clipProblem(error, readBefore: true)
                let step = composed == nil ? "Building the composition" : "The player"
                failureDetail = problem.detail.map { "\(step): \($0)" }
                state = .failed(problem.reason)
            }
        }
    }

    /// Measures in the background and puts the gains on the item when all are known.
    private func level(_ composed: FilmComposition, _ item: AVPlayerItem) {
        measuring = 0
        let (fractions, report) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        levelling = Task {
            let showing = Task {
                for await fraction in fractions where !Task.isCancelled && measuring != nil { measuring = fraction }
            }
            defer {
                report.finish()
                showing.cancel()
            }
            await beforeMeasuring?()
            do {
                try await SoundMeter.shared.measure(composed.sound) { report.yield($0) }
                let mix = await SoundMeter.shared.mix(for: composed.sound)
                guard !Task.isCancelled, player.currentItem === item else { return }
                composed.apply(mix, to: item)
                self.mix = mix
                levelsShort = film == nil ? nil : mix.shortfall
                measuring = nil
            } catch {
                guard !Task.isCancelled else { return }
                measuring = nil
                levelsProblem = "The sound levels could not be measured: \(describe(error))"
            }
        }
    }

    func togglePlay() {
        guard state == .ready else { return }
        if playing {
            pause()
        } else {
            if frame >= frameCount - 1 { seek(toFrame: 0) }
            stopped = nil
            keeper.play()
            playing = true
        }
    }

    func pause() {
        keeper.pause()
        playing = false
        refit()
    }

    func seek(toFrame target: Int) {
        // While the film is still opening, the newest wish is kept for when it is ready.
        if state == .opening { frame = max(target, 0) }
        guard state == .ready else { return }
        frame = min(max(target, 0), frameCount - 1)
        stopped = nil
        keeper.moved()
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
