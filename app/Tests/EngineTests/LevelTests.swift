import AVFoundation
import Testing
import TestClips
import os
@testable import Engine

// ffmpeg is the reference. Without it these tests fail and say so: they do not pass.
private let ffmpegPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/ffmpeg" }
    + ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]

/// ffmpeg's ebur128 on the first sound of a file, or on a stretch of it.
func reference(_ url: URL, from: Double? = nil, seconds: Double? = nil) throws -> (lufs: Double, peak: Double) {
    guard let ffmpeg = ffmpegPaths.first(where: FileManager.default.isExecutableFile) else {
        throw Failure("ffmpeg is missing: the measurement cannot be checked. Install it (brew install ffmpeg).")
    }
    let out = try TemporaryFolder()
    let found = out.url.appendingPathComponent("r128.txt")
    var arguments = ["-hide_banner", "-nostdin", "-v", "error"]
    if let from { arguments += ["-ss", "\(from)"] }
    if let seconds { arguments += ["-t", "\(seconds)"] }
    arguments += ["-i", url.path, "-map", "0:a:0", "-af",
                  "ebur128=peak=true:metadata=1,ametadata=mode=print:file=\(found.path)", "-f", "null", "-"]
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure("ffmpeg could not measure \(url.lastPathComponent)") }
    var lufs: Double?, peak = 0.0
    for line in try String(contentsOf: found, encoding: .utf8).split(separator: "\n") {
        let value = line.split(separator: "=").last.flatMap { Double($0) } ?? 0
        if line.hasPrefix("lavfi.r128.I=") { lufs = value }
        if line.hasPrefix("lavfi.r128.true_peak") { peak = max(peak, value) }
    }
    return (try lufs.orThrow("no loudness from ffmpeg"), 20 * log10(peak))
}

extension Optional {
    func orThrow(_ what: String) throws -> Wrapped {
        guard let self else { throw Failure(what) }
        return self
    }
}

/// A stereo WAV file of float samples.
private func write(_ left: [Float], _ right: [Float], rate: Int = 48000, to url: URL) throws {
    var data = Data()
    func text(_ value: String) { data.append(contentsOf: value.utf8) }
    func number(_ value: Int, _ bytes: Int) {
        for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
    }
    text("RIFF"); number(36 + left.count * 8, 4); text("WAVE")
    text("fmt "); number(16, 4); number(3, 2); number(2, 2); number(rate, 4); number(rate * 8, 4); number(8, 2); number(32, 2)
    text("data"); number(left.count * 8, 4)
    let both = zip(left, right).flatMap { [$0, $1] }
    both.withUnsafeBytes { data.append(contentsOf: $0) }
    try data.write(to: url)
}

private func soft(_ wave: [Float], rate: Int) -> [Float] {
    var wave = wave
    let count = rate / 50
    for index in 0..<count {
        let weight = Float(index) / Float(count)
        wave[index] *= weight
        wave[wave.count - 1 - index] *= weight
    }
    return wave
}

private struct Noise {
    var state: UInt64
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Float(Double((z ^ (z >> 31)) >> 11) / Double(1 << 52) - 1)
    }
}

private func sine(_ hertz: Double, _ amplitude: Double, seconds: Double, rate: Int = 48000, phase: Double = 0) -> [Float] {
    (0..<Int(seconds * Double(rate))).map { Float(amplitude * sin(Double($0) / Double(rate) * 2 * .pi * hertz + phase)) }
}

private func noise(_ amplitude: Float, seconds: Double, seed: UInt64 = 1) -> [Float] {
    var random = Noise(state: seed)
    return (0..<Int(seconds * 48000)).map { _ in random.next() * amplitude }
}

/// Noise with its energy low, as most places sound.
private func rumble(_ amplitude: Float, seconds: Double, seed: UInt64 = 2) -> [Float] {
    var random = Noise(state: seed), held: Float = 0
    return (0..<Int(seconds * 48000)).map { _ in
        held = held * 0.98 + random.next() * 0.02
        return held * 8 * amplitude
    }
}

/// What the meter makes of a whole file.
private func measured(_ url: URL) async throws -> (lufs: Double?, peak: Double) {
    let slices = try await SoundMeter().slices(ofWhole: url)
    let loudness = integratedLoudness(gatingBlocks(slices.map(\.energy)).map { ($0, 1) })
    return (loudness, 20 * log10(Double(slices.map(\.peak).max() ?? 0)))
}

/// Integrated loudness of samples, with the meter.
private func loudness(_ left: ArraySlice<Float>, _ right: ArraySlice<Float>) -> Double? {
    var meter = SliceMeter()
    meter.add(Array(left), Array(right))
    meter.finish()
    return integratedLoudness(gatingBlocks(meter.slices.map(\.energy)).map { ($0, 1) })
}

private func peak(_ left: [Float], _ right: [Float]) -> Double {
    var meter = SliceMeter()
    meter.add(left, right)
    meter.finish()
    return 20 * log10(Double(meter.slices.map(\.peak).max() ?? 0))
}

extension OneAtATime {
struct LevelTests {
    init() { registerProfessionalFormats() }

    // The measurement, against ffmpeg. Stated tolerance: 0.1 LU for the integrated
    // loudness; for the true peak 0.3 dB under and 0.4 dB over ffmpeg.

    static let kinds = ["tone", "stereo noise", "low rumble", "40 Hz", "9 kHz", "between the samples",
                        "loud, silent and quiet", "claps", "96 kHz recording"]

    @Test(arguments: kinds)
    func theMeasurementAgreesWithFfmpeg(kind: String) async throws {
        let folder = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("sound.wav")
        var rate = 48000
        let sides: ([Float], [Float])
        switch kind {
        case "tone": sides = (sine(997, 0.1, seconds: 6), sine(997, 0.1, seconds: 6))
        case "stereo noise": sides = (noise(0.3, seconds: 6), noise(0.05, seconds: 6, seed: 7))
        case "low rumble": sides = (rumble(0.4, seconds: 6), rumble(0.4, seconds: 6, seed: 9))
        case "40 Hz": sides = (sine(40, 0.5, seconds: 5), sine(40, 0.25, seconds: 5))
        case "9 kHz": sides = (sine(9000, 0.5, seconds: 5), sine(9000, 0.5, seconds: 5))
        case "between the samples":
            // A quarter of the rate, sampled off its crests: the peak lies 3 dB above them.
            let wave = sine(12000, 0.7, seconds: 4, phase: .pi / 4)
            sides = (wave, wave)
        case "loud, silent and quiet":
            let wave = noise(0.3, seconds: 4) + level(0, seconds: 4) + noise(0.01, seconds: 4) + noise(0.1, seconds: 3)
            sides = (wave, wave)
        case "claps":
            let wave = TestRecordings.claps(at: [0.5, 1.9, 2.4, 4.1], seconds: 5, loudness: 0.9, noise: 0.01)
            sides = (wave, wave)
        default:
            rate = 96000
            let wave = sine(997, 0.2, seconds: 5, rate: rate)
            sides = (wave, wave)
        }
        // Where a sound begins or ends at full value, the reading between the samples depends
        // on the filter of whoever measures; the standard leaves that open. The kinds are
        // compared with 20 ms ramps, and the hard ends have their own test below.
        try write(soft(sides.0, rate: rate), soft(sides.1, rate: rate), rate: rate, to: url)

        let ours = try await measured(url)
        let theirs = try reference(url)

        let lufs = try ours.lufs.orThrow("no loudness")
        print(String(format: "levels: %@: %.3f LUFS (ffmpeg %.3f, %+.3f), true peak %.3f dB (ffmpeg %.3f, %+.3f)",
                     kind, lufs, theirs.lufs, lufs - theirs.lufs, ours.peak, theirs.peak, ours.peak - theirs.peak))
        #expect(abs(lufs - theirs.lufs) <= 0.1, "\(lufs) against ffmpeg's \(theirs.lufs)")
        // Reading low would let a peak past the limit: 0.3 dB. Reading high only costs level:
        // 0.4 dB, for noise that fills the band to its top, where the two filters differ.
        #expect(ours.peak - theirs.peak >= -0.3 && ours.peak - theirs.peak <= 0.4, "\(ours.peak) against ffmpeg's \(theirs.peak)")
    }

    /// A sound that starts and stops at full value: within 0.6 dB, which is more than the
    /// 0.5 dB the levelling keeps free under the peak limit leaves to spare.
    @Test func withHardEndsTheTruePeakIsNearFfmpegs() async throws {
        let folder = try TemporaryFolder()
        for (name, wave) in [("9 kHz", sine(9000, 0.5, seconds: 2)), ("12 kHz", sine(12000, 0.7, seconds: 2, phase: .pi / 4)),
                             ("noise", noise(0.3, seconds: 2))] {
            let url = folder.url.appendingPathComponent("\(name).wav")
            try write(wave, wave, to: url)
            let ours = try await measured(url).peak, theirs = try reference(url).peak
            print(String(format: "levels: hard ends, %@: true peak %.3f dB (ffmpeg %.3f, %+.3f)", name, ours, theirs, ours - theirs))
            #expect(abs(ours - theirs) <= 0.6, "\(name): \(ours) against ffmpeg's \(theirs)")
        }
    }

    @Test func silenceAndLessThanABlockHaveNoLoudness() {
        #expect(loudness(level(0, seconds: 2)[...], level(0, seconds: 2)[...]) == nil)
        let short = sine(997, 0.5, seconds: 0.3)
        #expect(loudness(short[...], short[...]) == nil)
    }

    // The levels on a film.

    private func film(_ clips: [Clip], levels: SoundLevels = SoundLevels()) throws -> Film {
        var film = Film(rate: FrameRate(25, 1), size: FrameSize(width: 64, height: 36))
        try film.apply(.levels(levels))
        for clip in clips { try film.apply(.append(clip, start: 0, count: clip.frameCount)) }
        return film
    }

    /// No fades, so that a scene's whole stretch can be measured.
    private var even: SoundLevels {
        var levels = SoundLevels()
        (levels.fadeIn, levels.fadeOut, levels.maxGain) = (0, 0, 30)
        return levels
    }

    @Test func aLoudAndAQuietSceneComeToTheTargetInTheExportedFile() async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let loud = try await sounding(folder, "loud.mov", sine(997, 0.5, seconds: 5))
        let quiet = try await sounding(folder, "quiet.mov", rumble(0.05, seconds: 5))
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film([loud, quiet], levels: even), to: target, meter: SoundMeter())

        for (name, from) in [("loud", 0.5), ("quiet", 5.5)] {
            let found = try reference(target, from: from, seconds: 4)
            print(String(format: "levels: %@ scene in the file: %.2f LUFS, %.2f dBTP", name, found.lufs, found.peak))
            #expect(abs(found.lufs + 14) <= 0.5, "\(name): \(found.lufs) LUFS")
        }
        let whole = try reference(target)
        #expect(abs(whole.lufs + 14) <= 0.5 && whole.peak <= -1, "\(whole)")
        #expect(try await Written(target).frames == 250)
    }

    /// At most 12 dB: a very quiet scene stays under the target, turned up and not reshaped.
    /// The largest gain holds a scene's own gain only: beside a loud one a very quiet scene
    /// stays quieter. The gain of the film is not held by it.
    @Test func aQuietSceneIsNotTurnedUpMoreThanTheLimit() async throws {
        let folder = try TemporaryFolder()
        let quiet = try await sounding(folder, "quiet.mov", sine(997, 0.01, seconds: 4))
        let loud = try await sounding(folder, "loud.mov", sine(997, 0.2, seconds: 4))
        var levels = even
        (levels.maxGain, levels.crossfade) = (12, 0)

        let both = try await mixedSound(film([loud, quiet], levels: levels))

        // The tones are about -14 and -40 LUFS: 26 dB apart, less the 12 dB of the quiet one.
        let first = try #require(loudness(both.left[0..<4 * rate48], both.right[0..<4 * rate48]))
        let second = try #require(loudness(both.left[(9 * rate48 / 2)...], both.right[(9 * rate48 / 2)...]))
        #expect(abs((first - second) - 14) < 0.5, "\(first), \(second)")

        let alone = try await mixedSound(film([quiet], levels: levels))
        #expect(abs(try #require(loudness(alone.left[...], alone.right[...])) + 14) < 0.1)
    }

    /// Sharp sounds do not hold a scene under the target: the limiter takes their peaks, and
    /// leaves what lies between them in its shape.
    @Test func sharpSoundsAreLimitedAndTheSceneReachesTheTarget() async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let wave = TestRecordings.claps(at: [0.5, 1.5, 2.5, 3.5], seconds: 4, loudness: 0.9, noise: 0.02)
        let claps = try await sounding(folder, "claps.mov", wave)
        let sound = try await mixedSound(film([claps], levels: even))

        // Well after a clap one gain lies over the noise.
        let quiet = rate48..<(rate48 + rate48 / 4)
        let gain = quiet.map { abs(sound.left[$0]) }.max()! / quiet.map { abs(wave[$0]) }.max()!
        let off = quiet.map { abs(sound.left[$0] - wave[$0] * gain) }.max()!
        #expect(off < 0.001, "one gain between the claps: \(off)")
        #expect(peak(sound.left, sound.right) <= -1.4, "\(peak(sound.left, sound.right))")
        #expect(abs(try #require(loudness(sound.left[...], sound.right[...])) + 14) <= 0.1)

        let target = out.url.appendingPathComponent("film.mp4")
        try await export(film([claps], levels: even), to: target, meter: SoundMeter())
        let found = try reference(target)
        print(String(format: "levels: claps in the file: %.2f LUFS, %.2f dBTP", found.lufs, found.peak))
        #expect(found.peak <= -1, "\(found.peak) dBTP in the file")
    }

    /// Two scenes at the peak limit sound at once in a crossfade and stay under it.
    @Test func aCrossfadeOfTwoScenesAtTheLimitStaysUnderIt() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", sine(997, 0.9, seconds: 4))
        let b = try await sounding(folder, "b.mov", sine(997, 0.9, seconds: 4))
        var levels = even
        (levels.target, levels.crossfade) = (-5, 1)
        var film = try film([], levels: levels)
        try film.apply(.append(a, start: 0, count: 60))
        try film.apply(.append(b, start: 25, count: 60))

        let sound = try await mixedSound(film)

        #expect(sound.plan.crossfades.map(\.before) == [Int64(rate48 / 2)])
        #expect(peak(sound.left, sound.right) <= -1.4, "\(peak(sound.left, sound.right))")
        #expect(jump(sound.left) < 0.12, "no more than the tone itself steps: \(jump(sound.left))")
    }

    /// The film as a whole reaches the target when a scene is held down by a limit.
    @Test func theFilmIsBroughtToTheTargetWhereSceneLimitsAllow() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", sine(997, 0.1, seconds: 6))
        let quiet = try await sounding(folder, "b.mov", sine(997, 0.016, seconds: 2))
        var levels = even
        levels.maxGain = 20
        let sound = try await mixedSound(film([a, quiet], levels: levels))

        let whole = try #require(loudness(sound.left[...], sound.right[...]))
        let first = try #require(loudness(sound.left[0..<5 * rate48], sound.right[0..<5 * rate48]))
        print(String(format: "levels: film %.2f LUFS, the scene with room %.2f", whole, first))
        #expect(abs(whole + 14) <= 0.3, "\(whole)")
        #expect(first > -14, "the scene with room makes up for the held one: \(first)")
    }

    /// The film's gain comes from an estimate of its loudness. The ramps of a cut without
    /// material to overlap take sound away, as much as the film's fades do. The film of
    /// `smoke.sh levels`, with its values.
    @Test func theFilmsLoudnessCountsTheRampsOfItsCuts() async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let loud = try await sounding(folder, "loud.mov", TestRecordings.claps(at: [1, 2.5, 4, 5], seconds: 6,
                                                                               loudness: 0.6, noise: 0.3))
        let quiet = try await sounding(folder, "quiet.mov", TestRecordings.claps(at: [1, 2.5, 4, 5], seconds: 6,
                                                                                 loudness: 0.06, noise: 0.03))
        var levels = SoundLevels()
        (levels.target, levels.fadeIn, levels.fadeOut, levels.crossfade) = (-18, 2, 3, 0.8)
        var film = try film([loud, quiet], levels: levels)
        try film.apply(.crossfade(2, 1.5))
        // Before the encoder: AAC takes some of the highs of full-band noise, and with them
        // loudness, which is no matter of the gain.
        let sound = try await mixedSound(film)
        let target = out.url.appendingPathComponent("mix.wav")
        try write(sound.left, sound.right, to: target)

        let found = try reference(target)
        print(String(format: "levels: film with ramps at its cut, as mixed: %.2f LUFS, %.2f dBTP", found.lufs, found.peak))
        #expect(abs(found.lufs + 18) <= 0.1, "\(found.lufs) LUFS")
        #expect(found.peak <= -1)
    }

    @Test func aSplitTakeHasOneGain() async throws {
        let folder = try TemporaryFolder()
        // Quiet in its first half, loud in its second: one gain over both.
        let wave = sine(997, 0.05, seconds: 3) + sine(997, 0.2, seconds: 3)
        let a = try await sounding(folder, "a.mov", wave)
        var film = try film([a], levels: even)
        let whole = try await mixedSound(film)
        try film.apply(.split(1, at: 75))
        let split = try await mixedSound(film)

        #expect(split.left == whole.left)
    }

    @Test func aFilmThatIsNotLevelledKeepsItsLevels() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", level(0.02, seconds: 2))
        var levels = SoundLevels.fades(crossfade: 0.5)
        levels.levelled = false
        let meter = SoundMeter()
        let sound = try await mixedSound(film([a], levels: levels), meter: meter)

        #expect(abs(sound.left[rate48] - 0.02) < 0.0001)
        #expect(await meter.slicesRead == 0, "nothing is measured")
    }

    // What was measured is kept.

    @Test func whatWasMeasuredIsNotReadAgainAfterEdits() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", sine(997, 0.1, seconds: 6))
        let b = try await sounding(folder, "b.mov", sine(997, 0.2, seconds: 6))
        var film = try film([a, b])
        let meter = SoundMeter()
        _ = try await mixedSound(film, meter: meter)
        let read = await meter.slicesRead
        #expect(read == 120, "\(read)")

        try film.apply(.trim(1, start: 10, count: 100))
        try film.apply(.split(2, at: 160))
        try film.apply(.move(3, before: 1))
        var levels = film.levels
        (levels.target, levels.crossfade) = (-20, 1)
        try film.apply(.levels(levels))
        let composed = try await composition(for: film)
        #expect(await meter.mix(for: composed.sound).complete, "all is known before measuring")
        try await meter.measure(composed.sound)
        #expect(await meter.slicesRead == read)
    }

    // Invariant I2: one composition, one set of gains.

    private func levelledFilm(_ folder: TemporaryFolder) async throws -> Film {
        // Sixteen channels, as a camera file has, with the sound in two of them.
        let many = folder.url.appendingPathComponent("many.mov")
        try await TestClips.write(to: many, frames: 75, width: 64, height: 36, fps: 25,
                                  sound: [0.2, 0.05] + Array(repeating: 0, count: 12) + [0.1, 0])
        let a = try await sounding(folder, "a.mov", TestRecordings.claps(at: [0.4, 1.4, 2.4], seconds: 3, noise: 0.1))
        let b = try await openClip(many)
        var film = try film([], levels: SoundLevels())
        try film.apply(.append(a, start: 0, count: 50))
        try film.apply(.append(b, start: 10, count: 50))
        try film.apply(.append(a, start: 60, count: 15))
        return film
    }

    @Test func aReaderWithTheViewersAudioMixGivesTheExportsSamples() async throws {
        let folder = try TemporaryFolder()
        let film = try await levelledFilm(folder)
        let meter = SoundMeter()
        let exported = try await mixedSound(film, meter: meter)
        let composed = try await composition(for: film)
        let mix = await meter.mix(for: composed.sound)
        #expect(mix.complete && mix.gains.contains { $0 != 1 })

        let heard = Heard2(composed.sound.tracks.count, count: exported.left.count)
        let audioMix = try #require(composed.audioMix(mix, heard: heard.take))
        nonisolated(unsafe) let reading = (composed.composition, audioMix)
        try await onOwnThread {
            let reader = try AVAssetReader(asset: reading.0)
            let output = AVAssetReaderAudioMixOutput(audioTracks: reading.0.tracks(withMediaType: .audio), audioSettings: soundOutput)
            output.audioMix = reading.1
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? Failure("cannot read") }
            while output.copyNextSampleBuffer() != nil {}
        }

        let off = heard.difference(from: exported.left, exported.right)
        print("levels: reader tap against export, \(off.compared) samples, largest difference \(off.most)")
        #expect(off.compared > exported.left.count * 9 / 10)
        #expect(off.most < 0.0005, "\(off)")
    }

    /// The same, from a player that plays the item as the viewer does.
    @MainActor @Test func thePlayerHearsWhatTheExportWrites() async throws {
        let folder = try TemporaryFolder()
        let film = try await levelledFilm(folder)
        let meter = SoundMeter()
        let exported = try await mixedSound(film, meter: meter)
        let composed = try await composition(for: film)
        let mix = await meter.mix(for: composed.sound)

        let heard = Heard2(composed.sound.tracks.count, count: exported.left.count)
        let item = composed.playerItem(mix: mix)
        item.audioMix = composed.audioMix(mix, heard: heard.take)
        let player = AVPlayer(playerItem: item)
        // Not `isMuted`: a muted player stops handing sound to the taps after a few seconds.
        player.volume = 0
        player.play()
        let end = ContinuousClock.now + .seconds(20)
        while player.currentTime().seconds < composed.duration.seconds - 0.05, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
        }
        player.pause()

        let off = heard.difference(from: exported.left, exported.right)
        print("levels: player tap against export, \(off.compared) samples, largest difference \(off.most)")
        #expect(off.compared > exported.left.count * 8 / 10, "\(off.compared)")
        #expect(off.most < 0.0005, "\(off)")
    }

    // The export waits for the levels, and can be stopped while it does.

    @Test func theExportMeasuresBeforeItWrites() async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", sine(997, 0.05, seconds: 4))
        let meter = SoundMeter()
        let order = OSAllocatedUnfairLock(initialState: [String]())

        try await export(film([a], levels: even), to: out.url.appendingPathComponent("film.mp4"),
                         progress: { _ in order.withLock { $0.append("writing") } }, meter: meter,
                         measuring: { _ in order.withLock { $0.append("measuring") } })

        let steps = order.withLock { $0 }
        #expect(steps.first == "measuring" && steps.last == "writing")
        #expect(steps.lastIndex(of: "measuring")! < steps.firstIndex(of: "writing")!)
        #expect(abs(try reference(out.url.appendingPathComponent("film.mp4")).lufs + 14) <= 0.5)
    }

    @Test func anExportCancelledWhileMeasuringLeavesNothing() async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("long.wav")
        let wave = noise(0.1, seconds: 150)
        try write(wave, wave, to: url)
        let a = try await sounding(folder, "a.mov", [], frames: 25 * 150)
        var film = try film([a])
        try film.apply(.sound(.choose(clip: a.url, recording: url, measured: .seconds(0))))
        let meter = SoundMeter()
        let target = out.url.appendingPathComponent("film.mp4")
        let (started, start) = AsyncStream.makeStream(of: Double.self)
        let wrote = OSAllocatedUnfairLock(initialState: false)
        let made = film

        let task = Task {
            try await export(made, to: target, progress: { _ in wrote.withLock { $0 = true } }, meter: meter,
                             measuring: { start.yield($0) })
        }
        for await _ in started { break }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!wrote.withLock { $0 })
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.url.path).isEmpty)
        // What was read before the stop stays.
        #expect(await meter.slicesRead >= 600)
    }
}
}

/// Collects what the taps hand on and adds the tracks up.
final class Heard2: Sendable {
    private struct Sound {
        var left: [[Float]], right: [[Float]]
        var seen: [Bool]
    }
    private let sound: OSAllocatedUnfairLock<Sound>

    init(_ tracks: Int, count: Int) {
        sound = OSAllocatedUnfairLock(initialState: Sound(
            left: Array(repeating: Array(repeating: 0, count: count), count: tracks),
            right: Array(repeating: Array(repeating: 0, count: count), count: tracks),
            seen: Array(repeating: false, count: count)))
    }

    var take: SoundHeard {
        { track, first, step, left, right in
            guard step == 1, first > -1 else { return }
            self.sound.withLock { sound in
                for index in left.indices {
                    let at = Int(first) + index
                    guard at >= 0, at < sound.seen.count else { continue }
                    sound.left[track][at] = left[index]
                    sound.right[track][at] = right[index]
                    sound.seen[at] = true
                }
            }
        }
    }

    func difference(from left: [Float], _ right: [Float]) -> (compared: Int, most: Float) {
        sound.withLock { sound in
            var most: Float = 0, compared = 0
            for at in left.indices where sound.seen[at] {
                let sum = { (sides: [[Float]]) in max(-1, min(1, sides.reduce(0) { $0 + $1[at] })) }
                most = max(most, abs(sum(sound.left) - left[at]), abs(sum(sound.right) - right[at]))
                compared += 1
            }
            return (compared, most)
        }
    }
}
