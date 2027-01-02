import AVFoundation
import AppKit
import Engine

/// The playback measurement (check-real.sh playback, or VE_SMOKE=playback): builds films of
/// cuts from the clips of a folder, plays them in the window and counts the frames. The
/// clips are only read, and no picture of them is stored.
extension Smoke.Run {
    /// One stretch of playing: what arrived from the player and what changed on the screen.
    struct Stretch {
        var startMs = 0.0
        var tally: PlaybackTally
        var pollGapMs = 0.0
        var screenPictures = 0
        var longestHoldMs = 0.0
        var longHolds = 0
        /// How often the film stood and was set going again.
        var recoveries = 0
        /// Film frames that were late or dropped, split by where they fell.
        var atStart = 0, atCuts = 0, elsewhere = 0
    }

    private var load: String {
        var values = [0.0, 0.0, 0.0]
        getloadavg(&values, 3)
        return values.map { String(format: "%.1f", $0) }.joined(separator: " ")
    }

    /// Whether the screen is locked and how long nobody has used the Mac, as macOS says. A
    /// locked or unused screen can be drawn differently, so a run says which it had.
    private var presence: String {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let idle = CGEventType(rawValue: ~0).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        return "screen \(locked ? "locked" : "not locked"), Mac idle \(idle.map { "\(Int($0)) s" } ?? "unknown")"
    }

    mutating func playback(folder: URL) async throws {
        let environment = ProcessInfo.processInfo.environment
        let seconds = environment["VE_SECONDS"].flatMap(Double.init) ?? 30
        let report = URL(fileURLWithPath: environment["VE_REPORT"] ?? ".build/playback-report.md")
        if environment["VE_WINDOW"] == "large", let window, let screen = window.screen {
            window.setFrame(screen.visibleFrame, display: true)
        }
        // Keep the display on: a sleeping display shows no frames.
        let awake = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled], reason: "playback measurement")
        defer { ProcessInfo.processInfo.endActivity(awake) }

        // Up to six clips of each frame size, at one frame rate (the first clip's). VE_SKIP leaves
        // out the first clips of each size, to measure on files the Mac has not read lately.
        let skip = environment["VE_SKIP"].flatMap(Int.init) ?? 0
        var skipped: [Int: Int] = [:]
        var groups: [Int: [Clip]] = [:]
        var rate: FrameRate?
        for url in try clipFiles(in: folder) {
            if groups.count >= 2, groups.values.allSatisfy({ $0.count >= 6 }) { break }
            guard let clip = await readClip(url).clip else { continue }
            if rate == nil { rate = clip.rate }
            guard clip.rate == rate, clip.seconds >= 3, groups[clip.height, default: []].count < 6 else { continue }
            if skipped[clip.height, default: 0] < skip {
                skipped[clip.height, default: 0] += 1
                continue
            }
            groups[clip.height, default: []].append(clip)
        }
        guard let rate else { throw Failure("no clip in the folder can be opened") }

        var lines: [String] = []
        let sizes = groups.keys.sorted()
        var films: [(name: String, clips: [Clip])] = sizes.map { height in
            ("\(groups[height]![0].width)x\(height)", groups[height]!)
        }
        if sizes.count == 2 {
            let pairs = zip(groups[sizes[0]]!, groups[sizes[1]]!).flatMap { [$0, $1] }
            films.append(("both sizes in turn", Array(pairs.prefix(6))))
        }

        for (name, clips) in films {
            // Six cuts' worth: each segment takes the start of the next clip, or a later part of it.
            var film = Film(rate: rate)
            var used: [URL: Int] = [:]
            let wanted = Int(seconds / 6 * rate.perSecond)
            for index in 0..<6 {
                let clip = clips[index % clips.count]
                let start = used[clip.url, default: 0]
                let count = min(wanted, clip.frameCount - start)
                guard count > 0 else { continue }
                try film.apply(.append(clip, start: start, count: count))
                used[clip.url] = start + count
            }
            try model.useCheckLook(&film)
            let cuts = film.placements.dropFirst().map(\.start)

            if environment["VE_COMPARE"] != nil {
                lines.append(try await measure("cuts, decoded size (no scaling to the viewer)", name, film: film,
                                               cuts: cuts, scaled: false))
            }
            lines.append(try await measure("plain cuts", name, film: film, cuts: cuts, scaled: true))
            lines.append(try await jumps(name, film: film))

            let lower = clips[0], upper = clips[1 % clips.count]
            let upperStart = lower == upper ? lower.frameCount / 2 : 0
            let frames = min(Int(10 * rate.perSecond), lower.frameCount, upper.frameCount - upperStart)
            let composed = try await overlapComposition(lower, upper, upperStart: upperStart, frames: frames,
                                                        size: film.size)
            model.viewer.show(measured: composed, rate: rate, frameCount: frames)
            lines.append(row("two clips overlapping", name, try await stretch("overlap \(name)", from: 0, to: frames, cuts: [])))
        }

        let viewer = model.viewer.viewSize.map { "\(Int($0.width))x\(Int($0.height))" } ?? "unknown"
        let screen = window?.screen
        let text = """
            # Playback measurement

            \(Date().formatted(.iso8601)), \(framesPerSecond(rate)), window \(Int(window?.frame.width ?? 0))x\(Int(window?.frame.height ?? 0)) points, \
            picture area \(viewer) pixels, screen \(screen?.maximumFramesPerSecond ?? 0) Hz, film 3840x2160, look \(environment["VE_LOOK"] ?? "gen5"), sound muted, at the end \(presence).

            | what | clips | start-up | frames due | dropped | late | at start / cuts / elsewhere | worst delay | pictures on screen | longest on screen | held too long | load average | recoveries |
            |---|---|---|---|---|---|---|---|---|---|---|---|---|
            \(lines.joined(separator: "\n"))

            """
        try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: report, atomically: true, encoding: .utf8)
        print(text)
        print("smoke:        report written to \(report.path)")
    }

    private func row(_ what: String, _ clips: String, _ s: Stretch) -> String {
        "| \(what) | \(clips) | \(Int(s.startMs)) ms | \(s.tally.expected) | \(s.tally.dropped.count) | \(s.tally.late.count) "
            + "| \(s.atStart) / \(s.atCuts) / \(s.elsewhere) | \(Int(s.tally.worstDelayMs)) ms | \(s.screenPictures) "
            + "| \(Int(s.longestHoldMs)) ms | \(s.longHolds) | \(load) | \(s.recoveries) |"
    }

    /// Frame numbers as stretches: "370-387, 722".
    private func ranges(_ frames: [Int]) -> String {
        var found: [(Int, Int)] = []
        for frame in frames {
            if let last = found.last, frame == last.1 + 1 { found[found.count - 1].1 = frame }
            else { found.append((frame, frame)) }
        }
        return "[" + found.map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0)-\($0.1)" }.joined(separator: ", ") + "]"
    }

    private func ready(_ what: String) async throws {
        try await wait("\(what) in the viewer", seconds: 60) { model.viewer.state != .opening }
        guard model.viewer.state == .ready else { throw Failure("\(what) does not play: \(model.viewer.state)") }
        model.viewer.player.isMuted = true
        // The frames are counted with the film's levels and its limiter on the sound.
        try await wait("the levels of \(what)", seconds: 300) { model.viewer.measuring == nil }
        if let mix = model.viewer.mix, model.viewer.film != nil {
            print(String(format: "smoke:        %@: levels measured, the limiter takes up to %.1f dB over %d points",
                         what, -20 * log10(Double(mix.limiter.min() ?? 1)), mix.limiter.count))
        }
        // Let the window lay out and the first picture appear before the clock starts.
        try await Task.sleep(for: .seconds(1))
    }

    mutating func measure(_ what: String, _ clips: String, film: Film, cuts: [Int], scaled: Bool)
        async throws -> String
    {
        model.viewer.show(film: film, at: 0)
        try await ready(clips)
        if !scaled { model.viewer.player.currentItem?.videoComposition = model.viewer.composed?.videoComposition }
        return row(what, clips, try await stretch("\(what) \(clips)", from: 0, to: film.frameCount, cuts: cuts))
    }

    /// Plays from the frame the viewer is on until frame `to` and counts what arrived.
    private mutating func stretch(_ what: String, from: Int, to: Int, cuts: [Int]) async throws -> Stretch {
        try await ready(what)
        let viewer = model.viewer
        let rate = viewer.rate
        guard let item = viewer.player.currentItem, let window, let picture = window.contentView?.playerView else {
            throw Failure("\(what): no picture area in the window")
        }
        let witness = ScreenWitness()
        try await witness.start(window: window, picture: picture)
        let meter = FrameMeter(item: item, rate: rate)
        meter.start()
        try await Task.sleep(for: .milliseconds(300))

        let recovered = viewer.recoveries
        let pressed = CACurrentMediaTime()
        viewer.togglePlay()
        // Start-up: until the player hands out the first picture after the one it stood on.
        try await wait("\(what) to start", seconds: 30) { meter.seen.contains { $0.frame > from } }
        let started = CACurrentMediaTime()
        let first = meter.seen.first { $0.frame > from }!.frame
        let limit = Double(to - from) / rate.perSecond + 15
        try await wait("\(what) to end", seconds: limit) { viewer.player.currentTime().seconds >= rate.time(ofFrame: to - 1).seconds }
        let ended = CACurrentMediaTime()
        try await Task.sleep(for: .milliseconds(200))
        viewer.pause()
        let seen = await meter.stop()
        let screen = await witness.stop().filter { $0 >= started && $0 <= ended }

        var result = Stretch(tally: PlaybackTally(seen.arrivals, from: first, through: to - 1, rate: rate))
        result.recoveries = viewer.recoveries - recovered
        result.startMs = (started - pressed) * 1000
        result.pollGapMs = seen.longestPollGapMs
        let holds = zip(screen.dropFirst(), screen).map { $0 - $1 }
        result.screenPictures = screen.count
        result.longestHoldMs = (holds.max() ?? 0) * 1000
        // Where the longest picture stood, by the time the screen showed it.
        var stood = "nowhere"
        if let longest = holds.indices.max(by: { holds[$0] < holds[$1] }) {
            let at = Double(first) / rate.perSecond + screen[longest] - started
            let place = PlaybackPlace(of: Int(at * rate.perSecond), from: from, cuts: cuts, rate: rate)
            stood = String(format: "at film %.2f s (%@)", at, String(describing: place))
        }
        // A frame stays one frame's duration, rounded to the screen's refreshes.
        let allowed = 1 / rate.perSecond + 1.25 / Double(max(window.screen?.maximumFramesPerSecond ?? 60, 1))
        result.longHolds = holds.filter { $0 > allowed }.count
        for frame in Set(result.tally.dropped + result.tally.late) {
            switch PlaybackPlace(of: frame, from: from, cuts: cuts, rate: rate) {
            case .start: result.atStart += 1
            case .cut: result.atCuts += 1
            case .elsewhere: result.elsewhere += 1
            }
        }
        print("smoke:        \(what): started after \(Int(result.startMs)) ms, \(result.tally.shown) of \(result.tally.expected) frames, "
            + "\(result.tally.dropped.count) dropped, \(result.tally.late.count) late, worst \(Int(result.tally.worstDelayMs)) ms; "
            + "screen \(screen.count) pictures, longest \(Int(result.longestHoldMs)) ms \(stood), \(result.longHolds) held too long; "
            + "longest poll gap \(Int(seen.longestPollGapMs)) ms, recovered \(result.recoveries) times, load \(load), \(presence)")
        print("smoke:        dropped \(ranges(result.tally.dropped)) late \(ranges(result.tally.late)) cuts \(cuts)")
        check(result.tally.shown > 0 && screen.count > 0, "\(what): frames arrived and the screen changed")
        let faults = playbackFaults(dropped: result.tally.dropped, from: from, cuts: cuts, rate: rate,
                                    longestHoldMs: result.longestHoldMs)
        check(faults.isEmpty, "\(what): no picture is missing or stands still"
            + (faults.isEmpty ? "" : ": " + faults.joined(separator: ", ")))
        return result
    }

    /// Jumps while playing: how long until the picture at the new place, and how the second
    /// after it plays.
    mutating func jumps(_ clips: String, film: Film) async throws -> String {
        model.viewer.show(film: film, at: 0)
        try await ready(clips)
        let viewer = model.viewer
        let rate = viewer.rate
        guard let item = viewer.player.currentItem else { throw Failure("no item") }
        let second = Int(rate.perSecond.rounded())
        var waits: [Double] = []
        var due = 0, dropped = 0, late = 0
        var faults: [String] = []
        var worst = 0.0
        let recovered = viewer.recoveries
        viewer.togglePlay()
        try await Task.sleep(for: .seconds(1))
        for part in [13, 3, 17, 7, 1, 15, 9, 5] {  // twentieths of the film, forwards and back
            let target = film.frameCount * part / 20
            let meter = FrameMeter(item: item, rate: rate)
            let asked = CACurrentMediaTime()
            viewer.seek(toFrame: target)
            meter.start()
            try await wait("the jump to frame \(target)", seconds: 30) {
                meter.seen.contains { $0.frame > target && $0.frame < target + 2 * second }
            }
            waits.append((CACurrentMediaTime() - asked) * 1000)
            let first = meter.seen.first { $0.frame > target && $0.frame < target + 2 * second }!.frame
            try await Task.sleep(for: .milliseconds(1500))
            let seen = await meter.stop()
            meter.detach(from: item)
            let tally = PlaybackTally(seen.arrivals, from: first, through: first + second - 1, rate: rate)
            due += tally.expected
            dropped += tally.dropped.count
            late += tally.late.count
            worst = max(worst, tally.worstDelayMs)
            faults += playbackFaults(dropped: tally.dropped, from: first, cuts: film.placements.dropFirst().map(\.start),
                                     rate: rate).map { "after the jump to frame \(target) \($0)" }
        }
        viewer.pause()
        check(faults.isEmpty, "jumps \(clips): no picture is missing or stands still"
            + (faults.isEmpty ? "" : ": " + faults.joined(separator: ", ")))
        waits.sort()
        let median = Int(waits[waits.count / 2]), longest = Int(waits.last!)
        print("smoke:        jumps \(clips): picture after \(waits.map { Int($0) }) ms; in the second after: \(due) due, \(dropped) dropped, \(late) late; recovered \(viewer.recoveries - recovered) times")
        return "| 8 jumps while playing, the second after each | \(clips) | \(median) ms (longest \(longest)) | \(due) | \(dropped) | \(late) "
            + "| - | \(Int(worst)) ms | - | - | - | \(load) | \(viewer.recoveries - recovered) |"
    }
}

extension NSView {
    fileprivate var playerView: SizedPlayerView? {
        (self as? SizedPlayerView) ?? subviews.lazy.compactMap(\.playerView).first
    }
}
