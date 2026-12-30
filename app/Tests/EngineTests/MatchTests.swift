import AVFoundation
import Testing
import TestClips
@testable import Engine

/// A clip in `folder` whose camera sound has a clap at each of the given seconds.
private func clapped(_ folder: TemporaryFolder, _ name: String, seconds: Int, claps: [Double]?) async throws -> Clip {
    let url = folder.url.appendingPathComponent(name)
    let track = claps.map { TestRecordings.claps(at: $0, seconds: Double(seconds), seed: 1) }
    try await TestClips.write(to: url, frames: seconds * 24, width: 160, height: 90, fps: 24, track: track)
    return try await openClip(url)
}

/// A recording that hears the same claps `offset` seconds later than the camera does.
private func recording(_ folder: TemporaryFolder, _ name: String, seconds: Double, claps: [Double],
                       offset: Double) throws -> URL {
    let url = folder.url.appendingPathComponent(name)
    try TestRecordings.write(TestRecordings.claps(at: claps.map { $0 + offset }, seconds: seconds, loudness: 0.4,
                                                  noise: 0.02, seed: 2), to: url)
    return url
}

private let first = [1.5, 2.7, 4.1, 5.4]
private let second = [1.9, 2.4, 3.3, 5.0, 6.6]
private let third = [1.2, 3.9, 4.6, 6.1]

/// One test at a time: the helpers that read a file back block their thread.
@Suite(.serialized) struct MatchTests {
    init() { registerProfessionalFormats() }

    @Test(arguments: [1.237, -0.8])
    func anOffsetIsAudioTimeMinusVideoTime(offset: Double) async throws {
        let folder = try TemporaryFolder()
        let clip = try await clapped(folder, "a.mov", seconds: 8, claps: first)
        let wav = try recording(folder, "ZOOM0001.WAV", seconds: 8, claps: first, offset: offset)

        let matching = try await matchSounds([clip], with: [wav])

        let match = try #require(matching.matches[clip.url] ?? nil)
        #expect(match.recording == wav)
        let measured = try #require(match.measured.seconds)
        #expect(abs(measured - offset) < 0.002, "\(measured)")
        #expect(match.certainty > 0.9)
    }

    @Test func theFinePeakDecidesWhenTheHighestRoughPeakIsAtAWrongPlace() throws {
        let camera = TestRecordings.claps(at: first, seconds: 8, rate: 16000, seed: 1)
        // At 0.5 s the recording holds three of the four claps the camera heard. At 12 s it holds
        // four other knocks in the same rhythm: more alike roughly, and not the same sound.
        let same = TestRecordings.claps(at: first.prefix(3).map { $0 + 0.5 }, seconds: 24, rate: 16000, seed: 2)
        let alike = TestRecordings.claps(at: first.map { $0 + 12 }, seconds: 24, rate: 16000, noise: 0, clap: 999)
        let recording = zip(same, alike).map { $0 + $1 }

        let measured = try #require(findOffset(camera: camera, recording: recording))

        #expect(abs(measured - 0.5) < 0.002, "\(measured)")
    }

    @Test(arguments: [UInt64(2), 3, 4, 5, 6])
    func aWeakFinePeakDoesNotOverruleTheRhythm(seed: UInt64) throws {
        // Loud steady noise on both sides, and nowhere the same knocks: the sound itself can
        // decide nothing, so the place where the rhythm fits best stays.
        let camera = TestRecordings.claps(at: first, seconds: 8, rate: 16000, noise: 0.2, seed: 1)
        let some = TestRecordings.claps(at: first.prefix(3).map { $0 + 0.5 }, seconds: 24, rate: 16000, noise: 0.2,
                                        seed: seed, clap: 555)
        let all = TestRecordings.claps(at: first.map { $0 + 12 }, seconds: 24, rate: 16000, noise: 0, clap: 999)
        let recording = zip(some, all).map { $0 + $1 }

        let measured = try #require(findOffset(camera: camera, recording: recording))

        #expect(abs(measured - 12) < 0.13, "\(measured)")
    }

    @Test func recordingsArePairedByLengthAndOrder() async throws {
        let folder = try TemporaryFolder()
        let a = try await clapped(folder, "C002.mov", seconds: 8, claps: first)
        let b = try await clapped(folder, "C010.mov", seconds: 20, claps: second)
        let c = try await clapped(folder, "C011.mov", seconds: 40, claps: third)
        // One carries the clip's own name, one a Zoom name. The third clip has none.
        _ = try recording(folder, "C002.WAV", seconds: 8.2, claps: first, offset: 0.3)
        _ = try recording(folder, "ZOOM0002.WAV", seconds: 20.1, claps: second, offset: 0.2)
        try Data("x".utf8).write(to: folder.url.appendingPathComponent("._C002.WAV"))
        try Data("x".utf8).write(to: folder.url.appendingPathComponent("notes.txt"))

        let wavs = try recordingFiles(in: folder.url)
        let matching = try await matchSounds([c, a, b], with: wavs)

        #expect(wavs.map(\.lastPathComponent) == ["C002.WAV", "ZOOM0002.WAV"])
        #expect(matching.matches[a.url]??.recording.lastPathComponent == "C002.WAV")
        #expect(matching.matches[b.url]??.recording.lastPathComponent == "ZOOM0002.WAV")
        // Present with no match: the clip is known to have none.
        #expect(matching.matches.keys.contains(c.url) && (matching.matches[c.url] ?? nil) == nil)
    }

    @Test func clipsOfTheSameLengthAreToldApartByTheirSound() async throws {
        let folder = try TemporaryFolder()
        let a = try await clapped(folder, "C001.mov", seconds: 8, claps: first)
        // By length and order alone the first clip would take the second recording: a tie
        // goes to the later one, as in the Python tool.
        let own = try recording(folder, "ZOOM0007.WAV", seconds: 8, claps: first, offset: 0.25)
        let other = try recording(folder, "ZOOM0008.WAV", seconds: 8, claps: third, offset: 0.25)
        #expect(alignInOrder(durationCost(videos: [8], recordings: [8, 8]), skipPenalty: 6) == [0: 1])

        let matching = try await matchSounds([a], with: [own, other])

        #expect(matching.matches[a.url]??.recording == own)
    }

    @Test func aMeasurementThatCannotBeMadeIsFailedAndNeverZero() async throws {
        let folder = try TemporaryFolder()
        let mute = try await clapped(folder, "C001.mov", seconds: 8, claps: nil)
        let heard = try await clapped(folder, "C002.mov", seconds: 20, claps: first)
        let silent = folder.url.appendingPathComponent("ZOOM0002.WAV")
        try TestRecordings.write([Float](repeating: 0, count: 20 * 48000), to: silent)
        let wav = try recording(folder, "ZOOM0001.WAV", seconds: 8, claps: first, offset: 0.5)

        let matching = try await matchSounds([mute, heard], with: [wav, silent])

        for clip in [mute, heard] {
            let match = try #require(matching.matches[clip.url] ?? nil)
            #expect(match.measured.seconds == nil, "\(clip.name): \(match.measured)")
            #expect(match.measured.reason?.isEmpty == false)
        }
    }

    @Test func theAlignmentNeverCrossesAndSkipsWhatHasNoPartner() {
        // Videos of 10, 20, 30 and 40 s; the second was not recorded.
        let cost = durationCost(videos: [10, 20, 30, 40], recordings: [10.1, 30.2, 40.1])
        let pairs = alignInOrder(cost, skipPenalty: 6)
        #expect(pairs == [0: 0, 2: 1, 3: 2])
        #expect(alignInOrder(durationCost(videos: [10, 30], recordings: [30, 10]), skipPenalty: 6).count == 1)
    }
}

/// A clip of 2 s whose camera sound is a steady tone, so that it cannot be taken for the
/// recording.
private func toned(_ folder: TemporaryFolder, _ name: String) async throws -> Clip {
    try await generated(folder, name, width: 160, height: 90, frames: 48, sound: [0.25])
}

/// A recording of `seconds` with a tone between `from` and `to`.
private func burst(_ folder: TemporaryFolder, _ name: String, seconds: Double, from: Double, to: Double,
                   rate: Int = 48000) throws -> URL {
    let url = folder.url.appendingPathComponent(name)
    try TestRecordings.write(TestRecordings.tone(seconds: seconds, from: from, to: to, rate: rate), to: url, rate: rate)
    return url
}

private func matched(_ clip: Clip, _ recording: URL, _ offset: Double) -> SoundEdit {
    .matched([clip.url: SoundMatch(recording: recording, measured: .seconds(offset), certainty: 1)])
}

private let loud = 0.354  // the RMS of a tone of 0.5
private let camera = 0.177  // and of one of 0.25

/// Exports the film and checks that its sound has `level` between the given times, in both
/// channels.
private func expectSound(_ film: Film, _ stretches: [(Double, Double, Double)],
                         sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let out = try TemporaryFolder()
    let target = out.url.appendingPathComponent("film.mp4")
    try await export(film, to: target)
    let heard = try #require(try await Heard(target))
    for (from, to, level) in stretches {
        for channel in 0..<2 {
            let found = heard.loudness(channel: channel, from: from, to: to)
            #expect(abs(found - level) < 0.025, "\(from) to \(to) s: \(found), expected \(level)",
                    sourceLocation: sourceLocation)
        }
    }
}

extension MatchTests {
    /// The tone is at 1.0 to 1.5 s of the recording: at 1.0 - offset of the clip.
    @Test(arguments: [(0.5, 0.5), (-0.5, 1.5)])
    func theFilmCarriesTheRecordingAtItsOffset(offset: Double, at: Double) async throws {
        let folder = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        let wav = try burst(folder, "a.wav", seconds: 3, from: 1, to: 1.5, rate: 96000)
        var film = try Film.preview(of: a)
        try film.apply(.sound(matched(a, wav, offset)))

        var stretches = [(at + 0.05, at + 0.45, loud)]
        if at > 0.5 { stretches.append((0.05, at - 0.05, 0)) }
        if at + 0.5 < 2 { stretches.append((at + 0.55, 1.95, 0)) }
        try await expectSound(film, stretches)

        // The viewer's composition is the same one: its sound comes from the recording.
        let composed = try await composition(for: film)
        let track = try #require(try await composed.composition.loadTracks(withMediaType: .audio).first)
        let sources = try #require(track as? AVCompositionTrack).segments.compactMap(\.sourceURL)
        #expect(sources.map(\.lastPathComponent) == ["a.wav"])
    }

    @Test func whereTheRecordingDoesNotReachThereIsSilence() async throws {
        let folder = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        let wav = try burst(folder, "a.wav", seconds: 1, from: 0, to: 1)

        // Starts half a second into the clip and ends half a second before it does.
        var later = try Film.preview(of: a)
        try later.apply(.sound(matched(a, wav, -0.5)))
        try await expectSound(later, [(0.05, 0.45, 0), (0.55, 1.45, loud), (1.55, 1.95, 0)])

        // Already running when the clip starts, and over after 0.75 s.
        var earlier = try Film.preview(of: a)
        try earlier.apply(.sound(matched(a, wav, 0.25)))
        try await expectSound(earlier, [(0.05, 0.7, loud), (0.8, 1.95, 0)])
    }

    @Test func theOffsetFollowsThePieceOfTheClipOnTheFilm() async throws {
        let folder = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        let b = try await toned(folder, "b.mov")
        let wav = try burst(folder, "a.wav", seconds: 3, from: 1.5, to: 2)
        var film = Film(rate: a.rate, size: FrameSize(width: 160, height: 90))
        try film.apply(.append(b, start: 0, count: 24))
        // The second second of the clip: the recording from 1.25 s, its tone 0.25 s in.
        try film.apply(.append(a, start: 24, count: 24))
        try film.apply(.append(b, start: 0, count: 24))
        try film.apply(.sound(matched(a, wav, 0.25)))

        try await expectSound(film, [(0.05, 0.95, camera), (1.02, 1.22, 0), (1.3, 1.7, loud),
                                     (1.8, 1.97, 0), (2.05, 2.95, camera)])
    }

    @Test func aClipWithoutAMeasuredOffsetKeepsItsCameraSound() async throws {
        let folder = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        let wav = try burst(folder, "a.wav", seconds: 3, from: 1, to: 1.5)

        var none = try Film.preview(of: a)
        try none.apply(.sound(.matched([a.url: nil])))
        try await expectSound(none, [(0.05, 1.95, camera)])

        var failed = try Film.preview(of: a)
        try failed.apply(.sound(.matched([a.url: SoundMatch(recording: wav, measured: .failed("silent"),
                                                           certainty: 1)])))
        #expect(failed.sounds[a.url]?.offset == nil && failed.sounds.used(for: a.url) == nil)
        try await expectSound(failed, [(0.05, 1.95, camera)])
    }

    @Test func nothingIsWrittenBesideARecording() async throws {
        let folder = try TemporaryFolder(), other = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        var film = try Film.preview(of: a)
        try film.apply(.sound(matched(a, try burst(other, "take.aif", seconds: 1, from: 0, to: 1), 0)))

        let target = other.url.appendingPathComponent("film.mp4")

        #expect(refusal(for: target, of: film) != nil)
    }
}

extension MatchTests {
    /// Invariant I3: the sound changes through edit operations of the film, and what was set
    /// by hand is there after a second matching run.
    @Test func aCorrectionByHandSurvivesMatchingAgain() async throws {
        let folder = try TemporaryFolder()
        let a = try await clapped(folder, "C001.mov", seconds: 8, claps: first)
        let b = try await clapped(folder, "C002.mov", seconds: 20, claps: second)
        let own = try recording(folder, "C001.WAV", seconds: 8, claps: first, offset: 0.3)
        let their = try recording(folder, "C002.WAV", seconds: 20, claps: second, offset: 0.6)
        var film = try Film.adding(a, to: nil)
        try film.apply(.append(b, start: 0, count: 24))
        try film.apply(.sound(.matched(try await matchSounds([a, b], with: [own, their]).matches)))

        try film.apply(.sound(.type(clip: a.url, offset: -1.25)))
        let measured = await measureOffset(of: b, in: own)
        try film.apply(.sound(.choose(clip: b.url, recording: own, measured: measured)))
        try film.apply(.sound(.matched(try await matchSounds([a, b], with: [own, their]).matches)))

        #expect(film.sounds.used(for: a.url) == UsedSound(recording: own, offset: -1.25))
        #expect(film.sounds.used(for: b.url)?.recording == own)
        #expect(film.sounds[b.url]?.match?.recording == their)

        // The typed offset stays with its recording when a run no longer finds it.
        try film.apply(.sound(.matched([a.url: nil])))
        #expect(film.sounds.used(for: a.url) == UsedSound(recording: own, offset: -1.25))

        try film.apply(.sound(.matched(try await matchSounds([a, b], with: [own, their]).matches)))
        try film.apply(.sound(.backToMatch(clip: a.url)))
        try film.apply(.sound(.backToMatch(clip: b.url)))
        #expect(abs((film.sounds.used(for: a.url)?.offset ?? 0) - 0.3) < 0.002)
        #expect(film.sounds.used(for: b.url)?.recording == their)
    }

    @Test func anOffsetThatCannotBeRightIsRefusedAndChangesNothing() throws {
        let clip = URL(fileURLWithPath: "/clips/a.mov"), wav = URL(fileURLWithPath: "/clips/a.wav")
        var film = Film(rate: FrameRate(24, 1))
        // No recording: nothing to set an offset against.
        #expect(throws: (any Error).self) { try film.apply(.sound(.type(clip: clip, offset: 1))) }
        try film.apply(.sound(.matched([clip: SoundMatch(recording: wav, measured: .failed("silent"), certainty: 1)])))
        let before = film

        for offset in [31, -30.5, .nan, .infinity] {
            #expect(throws: (any Error).self) { try film.apply(.sound(.type(clip: clip, offset: offset))) }
        }
        #expect(film == before)

        // A typed offset, 0 among them, stands where the measurement failed.
        try film.apply(.sound(.type(clip: clip, offset: 0)))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: wav, offset: 0))
    }

    @Test func whatIsSetBeforeTheFirstClipGoesIntoTheFilm() async throws {
        let folder = try TemporaryFolder()
        let a = try await toned(folder, "a.mov")
        let wav = try burst(folder, "a.wav", seconds: 3, from: 1, to: 1.5)
        var book = SoundBook()
        try book.apply(matched(a, wav, 0.5))
        var film = try Film.adding(a, to: nil)

        try film.apply(.sounds(book))

        #expect(film.sounds.used(for: a.url) == UsedSound(recording: wav, offset: 0.5))
    }
}
