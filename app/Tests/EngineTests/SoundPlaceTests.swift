import AVFoundation
import Testing
import TestClips
@testable import Engine

extension OneAtATime {
@MainActor struct SoundPlaceTests {
    /// A film frame at 29.97 begins between two samples (every 1601.6). Each piece's sound is
    /// still taken from the nearest sample to its place, and at 25 from exactly its place.
    @Test(arguments: [FrameRate(30000, 1001), FrameRate(25, 1)])
    func eachPiecesSoundIsAtTheNearestSampleOfItsPlace(rate: FrameRate) async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        var state: UInt64 = 7
        let noise = (0..<48000 * 4).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1
            return Float(Int(state >> 40) % 2001 - 1000) / 5000
        }
        let url = clips.url.appendingPathComponent("n.mov")
        try await TestClips.write(to: url, frames: 120, width: 160, height: 90, fps: 30, track: noise,
                                  frameDuration: rate.time(ofFrame: 1))
        let clip = try await openClip(url)
        var film = Film(rate: rate, size: FrameSize(width: 160, height: 90))
        // The samples are checked at the level they were recorded at.
        try film.apply(.levels(.off))
        let starts = [4, 1, 3, 2, 10, 7, 5, 9]
        for start in starts { try film.apply(.append(clip, start: start, count: 11)) }
        let target = out.url.appendingPathComponent("f.mp4")
        try await export(film, to: target)
        func read(_ asset: AVAsset) async throws -> [Float] {
            let track = try await asset.loadTracks(withMediaType: .audio)[0]
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
            reader.add(output)
            reader.startReading()
            var all: [Float] = []
            while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
                var values = [Float](repeating: 0, count: block.dataLength / 4)
                _ = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
                let channels = Int(sample.formatDescription!.audioStreamBasicDescription!.mChannelsPerFrame)
                for i in stride(from: 0, to: values.count, by: channels) { all.append(values[i]) }
            }
            return all
        }
        let source = try await read(AVURLAsset(url: url)), made = try await read(AVURLAsset(url: target))
        let perFrame = 48000 / rate.perSecond
        for (index, start) in starts.enumerated() {
            // Where the piece begins on the film and in the clip, in samples.
            let a = Double(index * 11) * perFrame, s = Double(start) * perFrame
            let due = Int((a - s).rounded()), from = Int(a.rounded()) + 200
            // The shift at which the export's noise is the clip's.
            let best = (due - 4...due + 4).map { shift -> (shift: Int, likeness: Double) in
                var xy = 0.0, xx = 0.0, yy = 0.0
                for i in from..<from + 12000 where i - shift >= 0 && i - shift < source.count {
                    xy += Double(made[i] * source[i - shift])
                    xx += Double(made[i] * made[i])
                    yy += Double(source[i - shift] * source[i - shift])
                }
                return (shift, xy / (xx * yy).squareRoot())
            }.max { $0.likeness < $1.likeness }!
            #expect(best.shift == due && best.likeness > 0.9,
                    "piece \(index), \(a - s) samples: \(best.shift), likeness \(best.likeness)")
        }
    }
}
}
