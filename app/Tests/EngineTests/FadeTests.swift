import AVFoundation
import FilmDocuments
import Testing
import TestClips
@testable import Engine

/// Crossfades at the cuts and fades at both ends, checked on the samples the export writes.
/// The clips hold a constant value, so a sample is the weight that was given to it.
extension OneAtATime {
struct FadeTests {
    init() { registerProfessionalFormats() }

    /// Two clips of three seconds, 0.4 and 0.2, the film at 25 frames.
    private func pair(_ folder: TemporaryFolder) async throws -> (Clip, Clip) {
        (try await sounding(folder, "a.mov", level(0.4, seconds: 3)),
         try await sounding(folder, "b.mov", level(0.2, seconds: 3)))
    }

    private func film(_ levels: SoundLevels, _ pieces: [(Clip, start: Int, count: Int)],
                      rate: FrameRate = FrameRate(25, 1)) throws -> Film {
        var film = Film(rate: rate)
        try film.apply(.levels(levels))
        for (clip, start, count) in pieces { try film.apply(.append(clip, start: start, count: count)) }
        return film
    }

    private let half = Float(0.5).squareRoot()

    @Test func theStartingValuesAreThoseOfThePythonTool() {
        let levels = Film(rate: FrameRate(25, 1)).levels
        #expect(levels.levelled && levels.target == -14 && levels.peak == -1 && levels.maxGain == 12)
        #expect(levels.fadeIn == 1 && levels.fadeOut == 2 && levels.crossfade == 0.5)
    }

    @Test func aCrossfadeRunsOverTheCutWhereBothSidesHaveSound() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        // Both have spare material at the cut: a goes on, b began before.
        let sound = try await mixedSound(film(.fades(), [(a, 0, 50), (b, 25, 50)]))
        let cut = 2 * rate48, quarter = rate48 / 4

        #expect(sound.left.count == 4 * rate48, "the length of the film is not changed")
        #expect(sound.plan.crossfades.map(\.before) == [Int64(quarter)] && sound.plan.crossfades.map(\.after) == [Int64(quarter)])
        #expect(abs(sound.left[cut - quarter - 10] - 0.4) < 0.001)
        #expect(abs(sound.left[cut] - (0.4 + 0.2) * half) < 0.002, "both at once, equal power: \(sound.left[cut])")
        #expect(abs(sound.left[cut + quarter + 10] - 0.2) < 0.001)
        #expect(jump(sound.left) < 0.001 && sound.right == sound.left)
    }

    @Test func wholeClipsFadeOutAndInWithoutOverlapAndWithoutAClick() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        // Nothing of either file lies beyond the cut.
        let sound = try await mixedSound(film(.fades(), [(a, 0, 75), (b, 0, 75)]))
        let cut = 3 * rate48, quarter = rate48 / 4

        #expect(sound.left.count == 6 * rate48)
        #expect(sound.plan.crossfades.map(\.before) == [0] && sound.plan.crossfades.map(\.after) == [0])
        #expect(abs(sound.left[cut - quarter - 10] - 0.4) < 0.001)
        #expect(abs(sound.left[cut - quarter / 2] - 0.4 * half) < 0.002)
        #expect(abs(sound.left[cut - 1]) < 0.001 && abs(sound.left[cut]) < 0.001)
        #expect(abs(sound.left[cut + quarter / 2] - 0.2 * half) < 0.002)
        #expect(abs(sound.left[cut + quarter + 10] - 0.2) < 0.001)
        #expect(jump(sound.left) < 0.001)
    }

    @Test func aCrossfadeIsShortenedToWhatEachSideHas() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        // a has 2 frames (0.08 s) left after the cut; b has nothing before it.
        let sound = try await mixedSound(film(.fades(), [(a, 0, 73), (b, 0, 50)]))
        let cut = 73 * rate48 / 25

        #expect(sound.plan.crossfades.map(\.before) == [0])
        #expect(sound.plan.crossfades.map(\.after) == [Int64(2 * rate48 / 25)])
        #expect(sound.left.count == 123 * rate48 / 25)
        // b sounds from the cut, over the end of a; before the cut there is a alone.
        #expect(abs(sound.left[cut - 100] - 0.4) < 0.001)
        #expect(abs(sound.left[cut + 2 * rate48 / 25 + 10] - 0.2) < 0.001)
        #expect(jump(sound.left) < 0.002)
    }

    @Test func aClipShorterThanTheCrossfadeGivesHalfOfItselfToEachCut() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        var levels = SoundLevels.fades(crossfade: 2)
        let sound = try await mixedSound(film(levels, [(a, 0, 50), (b, 25, 5), (a, 60, 10)]))
        let spans = sound.plan.crossfades

        #expect(sound.left.count == 65 * rate48 / 25)
        // The middle clip is 0.2 s long: at most 0.1 s of it belongs to each cut.
        let limit = Int64(rate48 / 10)
        #expect(spans[0].before <= limit && spans[0].after <= limit && spans[1].before <= limit && spans[1].after <= limit)
        #expect(jump(sound.left) < 0.002, "\(jump(sound.left))")
        // In its middle the short clip is alone.
        #expect(abs(sound.left[2 * rate48 + rate48 / 10] - 0.2) < 0.002)

        // One frame: 20 ms for each cut.
        levels.crossfade = 5
        let shortest = try await mixedSound(film(levels, [(a, 0, 50), (b, 25, 1), (a, 60, 10)]))
        #expect(shortest.left.count == 61 * rate48 / 25 && jump(shortest.left) < 0.005, "\(jump(shortest.left))")
    }

    @Test func noCrossfadeIsAHardCutWithoutAClick() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        let sound = try await mixedSound(film(.fades(crossfade: 0), [(a, 0, 50), (b, 25, 50)]))
        let cut = 2 * rate48

        #expect(abs(sound.left[cut - 300] - 0.4) < 0.001 && abs(sound.left[cut + 300] - 0.2) < 0.001)
        #expect(jump(sound.left) < 0.003, "\(jump(sound.left))")
    }

    /// The two parts of a split take sound as one: not a sample is different.
    @Test func aSplitTakeSoundsAsBeforeTheSplit() async throws {
        let folder = try TemporaryFolder()
        let noise = TestRecordings.claps(at: [0.5, 1.5, 2.5], seconds: 3, noise: 0.2)
        let a = try await sounding(folder, "a.mov", noise)
        var film = try film(.fades(fadeIn: 0.5, fadeOut: 0.5), [(a, 0, 75)])
        let whole = try await mixedSound(film)

        try film.apply(.split(1, at: 30))
        try film.apply(.split(2, at: 31))
        let split = try await mixedSound(film)

        #expect(film.continues(2) && film.continues(3) && !film.continues(1))
        #expect(split.plan.runs.count == 1)
        #expect(split.left == whole.left && split.right == whole.right)

        // Moved apart they are two scenes again.
        try film.apply(.move(3, before: 1))
        #expect(!film.continues(1) && !film.continues(3))
        #expect(try await mixedSound(film).plan.runs.count == 2)
    }

    @Test func theFilmFadesInAndOutAndEndsInSilence() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        let levels = SoundLevels.fades(crossfade: 0, fadeIn: 1, fadeOut: 2)
        let sound = try await mixedSound(film(levels, [(a, 0, 75), (b, 0, 75)]))
        let total = 6 * rate48

        #expect(sound.left.count == total)
        #expect(sound.left[0] == 0 && sound.left[total - 1] == 0)
        #expect(abs(sound.left[rate48 / 2] - 0.4 * half) < 0.002, "half way in: \(sound.left[rate48 / 2])")
        #expect(abs(sound.left[rate48 + 10] - 0.4) < 0.001)
        #expect(abs(sound.left[total - 2 * rate48 - 10] - 0.2) < 0.001)
        #expect(abs(sound.left[total - rate48] - 0.2 * half) < 0.002, "half way out")

        // Longer than the film: the whole of it fades, both at once.
        let long = try await mixedSound(film(.fades(fadeIn: 30, fadeOut: 30), [(a, 0, 25)]))
        #expect(long.left.count == rate48 && long.left[0] == 0 && long.left[rate48 - 1] == 0)
        #expect(long.left.max()! < 0.4)
    }

    /// A recording that begins after the picture and ends before it: silence around it, and
    /// the sound comes and goes without a click. Nothing outside the file is taken.
    @Test func aRecordingThatDoesNotCoverTheClipStartsAndStopsWithoutAClick() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", level(0.1, seconds: 4))
        let wav = folder.url.appendingPathComponent("zoom.wav")
        try TestRecordings.write(level(0.5, seconds: 2), to: wav)
        var film = try film(.fades(), [(a, 0, 100)])
        try film.apply(.sound(.choose(clip: a.url, recording: wav, measured: .seconds(0))))
        // The recording is heard from one second of the picture on.
        try film.apply(.sound(.type(clip: a.url, offset: -1)))

        let sound = try await mixedSound(film)

        #expect(sound.left.count == 4 * rate48)
        #expect(sound.left[0..<rate48].allSatisfy { $0 == 0 }, "before the recording: silence")
        #expect(abs(sound.left[2 * rate48] - 0.5) < 0.001)
        #expect(sound.left[(3 * rate48)...].allSatisfy { $0 == 0 }, "after its end: silence")
        #expect(jump(sound.left) < 0.005, "\(jump(sound.left))")
    }

    @Test func aClipWithoutSoundIsSilenceThatTheNeighboursFadeInto() async throws {
        let folder = try TemporaryFolder()
        let (a, _) = try await pair(folder)
        let mute = try await generated(folder, "mute.mov", width: 64, height: 36, frames: 75, fps: 25)
        let sound = try await mixedSound(film(.fades(), [(a, 0, 50), (mute, 0, 50), (a, 25, 50)]))
        let quarter = rate48 / 4

        #expect(sound.left.count == 6 * rate48)
        #expect(abs(sound.left[2 * rate48] - 0.4 * half) < 0.002, "a fades over the cut into silence")
        #expect(sound.left[(2 * rate48 + quarter + 10)..<(4 * rate48 - quarter - 10)].allSatisfy { $0 == 0 })
        #expect(abs(sound.left[4 * rate48] - 0.4 * half) < 0.002, "and comes up over the cut after it")
        #expect(jump(sound.left) < 0.001)
    }

    /// Many cuts at 29.97 with clips of other rates: every cut stays at its picture.
    @Test func manyCutsAtAnOddRateDoNotDrift() async throws {
        let folder = try TemporaryFolder()
        // One clap at 0.5 s of the clip.
        let claps = TestRecordings.claps(at: [0.5], seconds: 2, noise: 0)
        let a = try await sounding(folder, "a.mov", claps, fps: 60)
        let film = try film(.fades(crossfade: 0.1), Array(repeating: (a, 0, 31), count: 40),
                            rate: FrameRate(30000, 1001))
        let sound = try await mixedSound(film)
        let expected = (40 * 31) * 1001 * rate48 / 30000

        #expect(abs(sound.left.count - expected) <= 1)
        let clap = claps.firstIndex { abs($0) > 0.1 }!
        for number in [0, 1, 20, 39] {
            let start = Int((Double(number * 31 * 1001 * rate48) / 30000).rounded())
            let found = (start..<sound.left.count).first { abs(sound.left[$0]) > 0.1 }
            #expect(found.map { abs($0 - start - clap) <= 2 } == true,
                    "clip \(number): the clap is \(found.map { $0 - start } ?? -1) samples in, \(clap) due")
        }
    }

    // The values as part of the film (invariant I3).

    @Test func theValuesAreEditsThatCanBeUndoneAndAreSaved() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        var film = try film(SoundLevels(), [(a, 0, 50), (b, 25, 50)])
        let before = film
        var levels = film.levels
        (levels.target, levels.fadeIn, levels.fadeOut, levels.crossfade) = (-18, 2, 3, 0.25)

        try film.apply(.levels(levels))
        try film.apply(.crossfade(2, 1.5))

        #expect(film.levels == levels && film.segment(2)?.crossfade == 1.5)
        let opened = try #require(try FilmFile.film(from: FilmFile.data(for: film)))
        #expect(opened == film)

        var undone = film
        try undone.apply(.restore(before, moved: []))
        #expect(undone.levels == SoundLevels() && undone.segment(2)?.crossfade == nil)

        try film.apply(.split(2, at: 60))
        #expect(film.segment(2)?.crossfade == 1.5 && film.segment(3)?.crossfade == nil)
        try film.apply(.move(2, before: 1))
        #expect(film.segment(2)?.crossfade == 1.5, "the setting goes with its clip")
        try film.apply(.crossfade(2, nil))
        #expect(film.segment(2)?.crossfade == nil)
    }

    @Test func valuesOutsideTheirRangeAreRefusedAndChangeNothing() async throws {
        let folder = try TemporaryFolder()
        let (a, b) = try await pair(folder)
        var film = try film(SoundLevels(), [(a, 0, 50), (b, 25, 50)])
        let before = film
        let wrong: [(inout SoundLevels) -> Void] = [
            { $0.target = 0 }, { $0.target = .nan }, { $0.peak = 1 }, { $0.maxGain = -1 }, { $0.fadeIn = -1 },
            { $0.fadeOut = 31 }, { $0.crossfade = .infinity },
        ]
        for change in wrong {
            var levels = film.levels
            change(&levels)
            #expect(throws: Failure.self) { try film.apply(.levels(levels)) }
        }
        #expect(throws: Failure.self) { try film.apply(.crossfade(2, 6)) }
        #expect(throws: Failure.self) { try film.apply(.crossfade(2, .nan)) }
        #expect(throws: Failure.self) { try film.apply(.crossfade(9, 1)) }
        #expect(film == before)
    }

    /// A film saved before there were values gets the starting ones, and its file is the
    /// same as before while nothing is changed.
    @Test func aFilmSavedBeforeGetsTheStartingValues() async throws {
        let folder = try TemporaryFolder()
        let (a, _) = try await pair(folder)
        let film = try film(SoundLevels(), [(a, 0, 50)])
        let data = try FilmFile.data(for: film)
        let text = try #require(String(data: data, encoding: .utf8))

        #expect(!text.contains("soundLevels") && !text.contains("crossfade") && !text.contains("fade"))
        #expect(try FilmFile.film(from: data)?.levels == SoundLevels())
    }

    @MainActor @Test func aChangeOfTheLevelsIsOneNamedStepOfTheDocument() async throws {
        let folder = try TemporaryFolder()
        let (a, _) = try await pair(folder)
        let document = FilmDocument()
        document.film = try film(SoundLevels(), [(a, 0, 50)])
        var levels = SoundLevels()
        levels.fadeOut = 4

        try document.perform("Set Sound Levels") { try $0.film?.apply(.levels(levels)) }
        #expect(document.undoManager?.undoActionName == "Set Sound Levels")
        document.undoManager?.undo()
        #expect(document.film?.levels == SoundLevels())
        document.undoManager?.redo()
        #expect(document.film?.levels.fadeOut == 4)
    }
}
}
