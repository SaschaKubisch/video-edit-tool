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

struct MatchTests {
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
