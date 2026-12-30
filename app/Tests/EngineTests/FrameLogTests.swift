import CoreMedia
import Testing
@testable import Engine

struct FrameLogTests {
    let rate = FrameRate(24, 1)

    @Test func aMissingFrameIsNamedWithWhatTheReaderReturnedForIt() {
        var log = FrameLog(rate: rate)
        for frame in [0, 1, 4, 5] { log.picture(at: rate.time(ofFrame: frame)) }
        log.noPicture(at: rate.time(ofFrame: 2), "a sample without a picture (0 samples, 0 bytes)")

        let said = log.missing(of: 6)

        #expect(said.contains("Frame 2 is missing: the reader returned only a sample without a picture (0 samples, 0 bytes)."))
        #expect(said.contains("Frame 3 is missing: the reader returned no sample for it."))
    }

    @Test func aPictureThatCameTwiceIsNamed() {
        var log = FrameLog(rate: rate)
        for frame in [0, 0, 2] { log.picture(at: rate.time(ofFrame: frame)) }

        #expect(log.missing(of: 3).contains("Frame 1 is missing"))
        #expect(log.missing(of: 3).contains("twice or outside the film: [0]"))
    }
}
