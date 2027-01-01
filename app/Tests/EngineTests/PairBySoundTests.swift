import AVFoundation
import Testing
import TestClips
@testable import Engine

/// Sound without events, at 48000 samples a second.
private func room(_ seconds: Double, seed: UInt64) -> [Float] {
    TestRecordings.claps(at: [], seconds: seconds, noise: 0.1, seed: seed)
}

/// A clip in `folder` whose camera sound is `sound`.
private func filmed(_ folder: TemporaryFolder, _ name: String, _ sound: [Float]) async throws -> Clip {
    let url = folder.url.appendingPathComponent(name)
    try await TestClips.write(to: url, frames: sound.count / 2000, width: 160, height: 90, fps: 24, track: sound)
    return try await openClip(url)
}

private func wav(_ folder: TemporaryFolder, _ name: String, _ sound: [Float]) throws -> URL {
    let url = folder.url.appendingPathComponent(name)
    try TestRecordings.write(sound, to: url)
    return url
}

/// `seconds` of `scene` from `start`.
private func part(_ scene: [Float], from start: Double, seconds: Double) -> [Float] {
    Array(scene[Int(start * 48000)..<Int((start + seconds) * 48000)])
}

extension OneAtATime.MatchTests {
    @Test func theSoundFindsARecordingWhateverItsLength() async throws {
        let folder = try TemporaryFolder()
        let scene = room(60, seed: 41)
        let clip = try await filmed(folder, "C001.mov", part(scene, from: 25, seconds: 20))
        // By length the first belongs to the clip; it was running long before, the other.
        let other = try wav(folder, "ZOOM0001.WAV", room(20, seed: 42))
        let own = try wav(folder, "ZOOM0002.WAV", part(scene, from: 0, seconds: 60))

        let matching = try await matchSounds([clip], with: [other, own])

        let match = try #require(matching.matches[clip.url] ?? nil)
        #expect(match.recording == own)
        #expect(!match.isUncertain)
        #expect(abs((match.measured.seconds ?? 99) - 25) < 0.002, "\(match.measured)")
    }

    /// Three pieces are too few to pick one recording out of many: the clip is not paired.
    @Test func aClipOfThreePiecesIsNotFoundBySearching() async throws {
        let folder = try TemporaryFolder()
        let scene = room(60, seed: 41)
        let clip = try await filmed(folder, "C001.mov", part(scene, from: 25, seconds: 12))
        let long = try wav(folder, "ZOOM0002.WAV", part(scene, from: 0, seconds: 60))

        let matching = try await matchSounds([clip], with: [long])

        #expect(matching.compared.map(\.agreement.agreeing) == [3])
        #expect(matching.matches.keys.contains(clip.url) && (matching.matches[clip.url] ?? nil) == nil)
    }

    /// The sound of a searched recording is large: no more are held than are compared at once,
    /// and the search gives what it gave before.
    @Test func onlyAFewRecordingsAreHeldWholeAtOnce() async throws {
        let folder = try TemporaryFolder()
        let scene = room(40, seed: 51)
        let found = try await filmed(folder, "C001.mov", part(scene, from: 10, seconds: 20))
        let lost = try await filmed(folder, "C002.mov", room(20, seed: 52))
        var recordings = try (1...9).map { try wav(folder, "ZOOM000\($0).WAV", room(30, seed: 60 + UInt64($0))) }
        recordings.append(try wav(folder, "ZOOM0010.WAV", scene))

        let matching = try await matchSounds([found, lost], with: recordings)

        let match = try #require(matching.matches[found.url] ?? nil)
        #expect(match.recording == recordings[9] && !match.isUncertain)
        #expect(abs((match.measured.seconds ?? 99) - 10) < 0.002, "\(match.measured)")
        // A clip that is nowhere is compared with every recording that no clip is sure of by name or place, each once.
        let tried = matching.compared.filter { $0.clip == lost.url }.map(\.recording.lastPathComponent)
        #expect(tried.sorted() == (1...10).map { String(format: "ZOOM%04d.WAV", $0) }, "\(tried)")
        #expect(matching.recordingsHeld <= 4, "\(matching.recordingsHeld) recordings held")
    }

    @Test func aRecordingWithTheClipsNameStaysWithIt() async throws {
        let folder = try TemporaryFolder()
        let scene = room(20, seed: 43)
        let clip = try await filmed(folder, "C001.mov", part(scene, from: 2, seconds: 12))
        let named = try wav(folder, "c001.wav", room(12, seed: 44))
        let same = try wav(folder, "ZOOM0001.WAV", part(scene, from: 1.5, seconds: 13))

        let matching = try await matchSounds([clip], with: [named, same])

        let match = try #require(matching.matches[clip.url] ?? nil)
        #expect(match.recording == named)
        #expect(match.isUncertain && match.certainty <= unclearOffset, "\(match)")
    }

    /// A recording goes to the clip whose sound it holds, not also to another that only comes
    /// before it by name and length.
    @Test func aRecordingFoundBySoundIsNotAlsoGivenToAnotherClip() async throws {
        let folder = try TemporaryFolder()
        let scene = room(30, seed: 45)
        let silentTake = try await filmed(folder, "C001.mov", room(12, seed: 46))
        let filmedScene = try await filmed(folder, "C002.mov", part(scene, from: 3, seconds: 12))
        let recording = try wav(folder, "ZOOM0001.WAV", part(scene, from: 2.5, seconds: 13))

        let matching = try await matchSounds([silentTake, filmedScene], with: [recording])

        #expect(matching.matches[filmedScene.url]??.recording == recording)
        #expect(matching.matches.keys.contains(silentTake.url) && (matching.matches[silentTake.url] ?? nil) == nil)
    }
}

extension OneAtATime.MatchTests {
    /// The user's decision of 30 December 2026: an uncertain recording is played only after
    /// the user confirms it. Invariant I3: confirming is an edit.
    @Test func anUncertainRecordingIsNotUsedUntilItIsConfirmed() throws {
        let clip = URL(fileURLWithPath: "/clips/a.mov"), take = URL(fileURLWithPath: "/clips/ZOOM0001.WAV")
        let other = URL(fileURLWithPath: "/clips/ZOOM0002.WAV")
        let unsure = SoundEdit.matched([clip: SoundMatch(recording: take, measured: .seconds(0.5),
                                                         certainty: unclearOffset)])
        var film = Film(rate: FrameRate(24, 1))
        try film.apply(.sound(unsure))
        #expect(film.sounds.used(for: clip) == nil)
        #expect(film.sounds[clip]?.isUnconfirmed == true)
        #expect(film.sounds[clip]?.recording == take, "the recording is named")

        try film.apply(.sound(.confirm(clip: clip)))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: take, offset: 0.5))
        #expect(film.sounds[clip]?.isUnconfirmed == false && film.sounds.hasHandSettings)

        // It is a hand setting: it survives matching again, also one that finds another.
        try film.apply(.sound(unsure))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: take, offset: 0.5))
        try film.apply(.sound(.matched([clip: SoundMatch(recording: other, measured: .seconds(2), certainty: 0.25)])))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: take, offset: 0.5))

        try film.apply(.sound(unsure))
        try film.apply(.sound(.backToMatch(clip: clip)))
        #expect(film.sounds.used(for: clip) == nil)

        // An offset the user typed, or a recording chosen by hand, is confirmed by that.
        try film.apply(.sound(.type(clip: clip, offset: -0.25)))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: take, offset: -0.25))
        try film.apply(.sound(.choose(clip: clip, recording: other, measured: .seconds(1))))
        #expect(film.sounds.used(for: clip) == UsedSound(recording: other, offset: 1))
    }

    @Test func thereIsNothingToConfirmWithoutAnUncertainMatch() throws {
        let clip = URL(fileURLWithPath: "/clips/a.mov"), take = URL(fileURLWithPath: "/clips/ZOOM0001.WAV")
        var film = Film(rate: FrameRate(24, 1))
        #expect(throws: (any Error).self) { try film.apply(.sound(.confirm(clip: clip))) }
        for match in [nil, SoundMatch(recording: take, measured: .failed("silent"), certainty: 0),
                      SoundMatch(recording: take, measured: .seconds(1), certainty: 1)] {
            try film.apply(.sound(.matched([clip: match])))
            let before = film
            #expect(throws: (any Error).self) { try film.apply(.sound(.confirm(clip: clip))) }
            #expect(film == before)
        }
    }

    @Test func theFilmPlaysAnUncertainRecordingOnlyOnceConfirmed() async throws {
        let folder = try TemporaryFolder()
        let a = try await generated(folder, "a.mov", width: 160, height: 90, frames: 48, sound: [0.25])
        let take = folder.url.appendingPathComponent("a.wav")
        try TestRecordings.write(TestRecordings.tone(seconds: 3, from: 0, to: 3), to: take)
        var film = try Film.preview(of: a)
        try film.apply(.sound(.matched([a.url: SoundMatch(recording: take, measured: .seconds(0.5),
                                                          certainty: unclearOffset)])))
        let out = try TemporaryFolder()

        func exported(_ name: String) async throws -> Double {
            let target = out.url.appendingPathComponent(name)
            try await export(film, to: target)
            return try #require(try await Heard(target)).loudness(channel: 0, from: 0.1, to: 1.9)
        }
        func sources() async throws -> Set<String> {
            let composed = try await composition(for: film)
            let tracks = try await composed.composition.loadTracks(withMediaType: .audio)
            return Set(tracks.flatMap { ($0 as? AVCompositionTrack)?.segments ?? [] }
                .compactMap { $0.sourceURL?.lastPathComponent })
        }

        // The camera's tone of 0.25 has an RMS of 0.177, the recording's of 0.5 has 0.354.
        #expect(try await sources() == ["a.mov"])
        #expect(abs(try await exported("camera.mp4") - 0.177) < 0.025)
        try film.apply(.sound(.confirm(clip: a.url)))
        #expect(try await sources() == ["a.wav"])
        #expect(abs(try await exported("confirmed.mp4") - 0.354) < 0.025)
    }
}

/// Room noise with a knock at each of the given seconds: the same knock in every track, as one
/// loud sound of a kitchen is much like the next.
private func knocked(_ seconds: Double, at times: [Double], seed: UInt64) -> [Float] {
    TestRecordings.claps(at: times, seconds: seconds, noise: 0.002, seed: seed)
}

extension OneAtATime.MatchTests {
    /// Two loud sounds 4 s apart are in two pieces of a short clip, and many recordings hold
    /// two that far apart: both pieces then agree, by chance. Among many recordings that is
    /// no proof.
    @Test func aShortClipIsNeverSureOfOneOfManyUnrelatedRecordings() async throws {
        let folder = try TemporaryFolder()
        let clip = try await filmed(folder, "C001.mov", knocked(9, at: [2, 6], seed: 50))
        // Far longer than the clip, so that none is its choice by length and order.
        let others = try (1...12).map { index in
            let at = Double(index) * 2.5
            return try wav(folder, "ZOOM00\(10 + index).WAV", knocked(45, at: [at, at + 4], seed: UInt64(50 + index)))
        }

        let matching = try await matchSounds([clip], with: others)

        let agreed = matching.compared.filter { $0.agreement.agreeing >= 2 }
        #expect(!agreed.isEmpty, "two pieces do agree by chance here")
        #expect(matching.compared.allSatisfy { !$0.sure }, "\(matching.compared.filter(\.sure).count) sure")
        #expect(matching.matches.keys.contains(clip.url) && (matching.matches[clip.url] ?? nil) == nil)
    }

    /// A recording named after a clip is that clip's, also when the clip is not in the folder:
    /// it is not a guess for another by length and order.
    @Test func aRecordingNamedAfterAnotherClipIsNotGuessedForOne() async throws {
        let folder = try TemporaryFolder()
        let clip = try await filmed(folder, "A002_01060506_C070.mov", room(12, seed: 61))
        let other = try wav(folder, "A002_01011542_C003.WAV", room(12, seed: 62))

        let matching = try await matchSounds([clip], with: [other])

        #expect(matching.matches.keys.contains(clip.url) && (matching.matches[clip.url] ?? nil) == nil)
    }

    /// The whole sound of a clip can fit best at a place its pieces do not: a loud sound that
    /// comes again. The next best places are looked at too.
    @Test func theRecordingIsFoundWhereTheWholeSoundFitsOnlySecondBest() {
        let scene = TestRecordings.claps(at: [], seconds: 40, rate: 16000, noise: 0.02, seed: 70)
        var camera = picked(Array(scene[0..<32 * 16000]), seed: 71)
        var recording = picked(scene, seed: 72) + TestRecordings.claps(at: [], seconds: 60, rate: 16000,
                                                                        noise: 0.02, seed: 73)
        // A long loud noise in the clip that the recording holds again, 60 s later: stronger than
        // all that the two share.
        let burst = TestRecordings.claps(at: [], seconds: 3, rate: 16000, noise: 0.9, seed: 74)
        for index in burst.indices {
            camera[5 * 16000 + index] += burst[index]
            recording[65 * 16000 + index] += burst[index]
        }

        let found = pieceAgreement(camera: camera, recording: recording)

        #expect(found.agreeing >= 6 && abs(found.seconds ?? 99) < 0.002, "\(found)")
    }
}

/// A sound as one of two microphones hears it, at 16000 samples a second.
private func picked(_ sound: [Float], seed: UInt64) -> [Float] {
    let own = TestRecordings.claps(at: [], seconds: Double(sound.count) / 16000, rate: 16000, noise: 0.01, seed: seed)
    return zip(sound, own).map { $0 + $1 }
}
