import Testing
import TestClips
@testable import Engine

/// Sound without events, as a room sounds: noise at 16000 samples a second.
private func room(_ seconds: Double, seed: UInt64) -> [Float] {
    TestRecordings.claps(at: [], seconds: seconds, rate: 16000, noise: 0.05, seed: seed)
}

/// What one of two microphones makes of a sound: a little noise of its own on top.
private func picked(_ sound: [Float], seed: UInt64) -> [Float] {
    let own = TestRecordings.claps(at: [], seconds: Double(sound.count) / 16000, rate: 16000, noise: 0.02, seed: seed)
    return zip(sound, own).map { $0 + $1 }
}

/// A clip's camera sound and a recording that was running `lead` seconds before the clip began
/// and went on for `after` seconds.
private func taken(clip: Double, lead: Double, after: Double) -> (camera: [Float], recording: [Float]) {
    let scene = room(lead + clip + after, seed: 21)
    let first = Int(lead * 16000)
    return (picked(Array(scene[first..<first + Int(clip * 16000)]), seed: 22), picked(scene, seed: 23))
}

extension OneAtATime.MatchTests {
    @Test(arguments: [0.75, -0.5, 2.3])
    func thePiecesOfTheRightRecordingAgreeOnItsOffset(offset: Double) throws {
        let scene = room(45, seed: 11)
        let camera = picked(Array(scene[80000..<80000 + 32 * 16000]), seed: 12)
        let first = 80000 - Int(offset * 16000)
        let recording = picked(Array(scene[first..<first + 36 * 16000]), seed: 13)

        let found = pieceAgreement(camera: camera, recording: recording)

        // The first piece lies before the recording where the clip starts earlier than it.
        #expect(found.pieces == (offset < 0 ? 7 : 8))
        #expect(found.agreeing == found.pieces)
        #expect(abs((found.seconds ?? 99) - offset) < 0.002, "\(found)")
    }

    @Test(arguments: [UInt64(31), 32, 33, 34, 35])
    func thePiecesOfAWrongRecordingDoNotAgree(seed: UInt64) {
        let camera = picked(room(32, seed: 11), seed: 12)

        let found = pieceAgreement(camera: camera, recording: room(34, seed: seed))

        // How many pieces the recording reaches depends on where the whole sound happens to fit.
        #expect(found.agreeing <= 1, "\(found)")
    }

    @Test func aClipShorterThanTwoPiecesGivesOnePieceOrNone() {
        let short = taken(clip: 5.2, lead: 0.2, after: 1)
        let one = pieceAgreement(camera: short.camera, recording: short.recording)
        #expect(one.pieces == 1 && one.agreeing == 1 && abs((one.seconds ?? 99) - 0.2) < 0.002, "\(one)")

        let shorter = taken(clip: 3.7, lead: 0.2, after: 1)
        #expect(pieceAgreement(camera: shorter.camera, recording: shorter.recording) == .none)

        // Decoded sound is often a little short of the clip: 8 s of clip are two pieces.
        let two = taken(clip: 7.95, lead: 0.2, after: 1)
        #expect(pieceAgreement(camera: two.camera, recording: two.recording).pieces == 2)
    }

    @Test func aRecordingMuchLongerThanTheClipIsSearchedEverywhere() {
        let long = taken(clip: 20, lead: 180, after: 100)

        let found = pieceAgreement(camera: long.camera, recording: long.recording)

        #expect(found.pieces == 5 && found.agreeing == 5, "\(found)")
        #expect(abs((found.seconds ?? 99) - 180) < 0.002, "\(found)")
    }

    /// A recording is transformed once for each size and that is used again for every clip.
    @Test func aRecordingPreparedOnceFindsTheSamePlaces() {
        let long = taken(clip: 20, lead: 30, after: 40)
        let recording = halved(long.recording)
        let prepared = Searched(recording)
        // The two short cameras need one size of transform, the long one another.
        let cameras = [long.camera, Array(long.camera.prefix(18 * 16000)), room(200, seed: 7)].map(halved)

        for camera in cameras + cameras {
            let places = fittingPlaces(camera: camera, recording: recording)
            #expect(!places.isEmpty)
            #expect(fittingPlaces(camera: camera, recording: prepared) == places)
        }
        #expect(prepared.transforms == 2)
    }

    @Test func soundThatHoldsNothingHasNoPieces() {
        let camera = room(20, seed: 1)
        #expect(pieceAgreement(camera: camera, recording: [Float](repeating: 0, count: 320000)) == .none)
        #expect(pieceAgreement(camera: camera, recording: []) == .none)
    }
}
