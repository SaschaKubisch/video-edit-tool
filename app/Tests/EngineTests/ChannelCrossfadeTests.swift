import AVFoundation
import Testing
import TestClips
@testable import Engine

// A composition track takes the channels of what is put into it first, so scenes of other
// channel counts lie on tracks of their own, and those that sound at once on two.

extension OneAtATime {
struct ChannelCrossfadeTests {
    /// A mono recording between a stereo clip and a camera file of sixteen channels, with a
    /// crossfade at both cuts. What is mixed is each file's own sound, moved to its place and
    /// weighted for equal power, to the sample: also at 29.97, where a film frame begins
    /// between two samples. The viewer's tap hears the same.
    @Test(arguments: [FrameRate(30000, 1001), FrameRate(25, 1)])
    func aCrossfadeBetweenOtherChannelCountsHoldsBothSounds(rate: FrameRate) async throws {
        let folder = try TemporaryFolder()
        var state: UInt64 = 11
        let noise = (0..<48000 * 2).map { _ -> Float in
            state = state &* 6364136223846793005 &+ 1
            return Float(Int(state >> 40) % 2001 - 1000) / 5000
        }
        func clip(_ name: String, sound: [Double] = [], track: [Float]? = nil) async throws -> Clip {
            let url = folder.url.appendingPathComponent(name)
            try await TestClips.write(to: url, frames: 60, width: 64, height: 36, fps: 30, sound: sound, track: track,
                                      frameDuration: rate.time(ofFrame: 1))
            return try await openClip(url)
        }
        let stereoClip = try await clip("two.mov", sound: [0.4, 0.2])
        let mono = try await clip("one.mov", track: noise)
        let many = try await clip("many.mov", sound: (0..<16).map { $0 % 2 == 0 ? 0.04 : 0.02 })
        // Each piece has sound before and after it, for the crossfades.
        let pieces = [(stereoClip, 10, 30), (mono, 15, 30), (many, 12, 30)]
        var film = Film(rate: rate, size: FrameSize(width: 64, height: 36))
        try film.apply(.levels(.fades(crossfade: 0.5)))
        for (piece, start, count) in pieces { try film.apply(.append(piece, start: start, count: count)) }

        let meter = SoundMeter()
        let mixed = try await mixedSound(film, meter: meter)

        // The same from the files alone.
        let perFrame = 48000 / rate.perSecond
        func sample(_ frames: Int) -> Int { Int((Double(frames) * perFrame).rounded()) }
        var left = [Float](repeating: 0, count: mixed.left.count), right = left
        let half = 12000
        var from = 0
        for (number, (piece, start, count)) in pieces.enumerated() {
            let source = try await sound(of: piece.url)
            let shift = Int((Double(from - start) * perFrame).rounded())
            let begins = sample(from), ends = sample(from + count)
            let first = number == 0, last = number == pieces.count - 1
            for at in (first ? 0 : begins - half)..<min(last ? ends : ends + half, left.count) {
                var weight: Float = 1
                if !first && at < begins + half {
                    weight = Float(sin((Double(at - begins + half) + 0.5) / Double(2 * half) * .pi / 2))
                }
                if !last && at >= ends - half {
                    weight = Float(cos((Double(at - ends + half) + 0.5) / Double(2 * half) * .pi / 2))
                }
                left[at] += weight * source.left[at - shift]
                right[at] += weight * source.right[at - shift]
            }
            from += count
        }
        // The film's last samples: a file's sound may end a sample before the last picture.
        let compared = 0..<mixed.left.count - 2
        let off = compared.map { max(abs(mixed.left[$0] - left[$0]), abs(mixed.right[$0] - right[$0])) }
        let most = off.max() ?? 1
        print(String(format: "levels: crossfades of 2, 1 and 16 channels at %.2f fps against the files, largest difference %.6f",
                     rate.perSecond, most))
        #expect(most < 0.001, "at sample \(off.firstIndex(of: most) ?? 0)")

        let composed = try await composition(for: film)
        #expect(composed.sound.tracks.count == 3, "one for each channel count: \(composed.sound.tracks.count)")
        let heard = Heard2(composed.sound.tracks.count, count: mixed.left.count)
        let audioMix = try #require(composed.audioMix(await meter.mix(for: composed.sound), heard: heard.take))
        nonisolated(unsafe) let reading = (composed.composition, audioMix)
        try await onOwnThread {
            let reader = try AVAssetReader(asset: reading.0)
            let output = AVAssetReaderAudioMixOutput(audioTracks: reading.0.tracks(withMediaType: .audio),
                                                     audioSettings: soundOutput)
            output.audioMix = reading.1
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? Failure("cannot read") }
            while output.copyNextSampleBuffer() != nil {}
        }
        let viewer = heard.difference(from: mixed.left, mixed.right)
        #expect(viewer.compared > mixed.left.count * 9 / 10, "\(viewer.compared)")
        #expect(viewer.most < 0.0005, "\(viewer)")
    }

    /// A player with a tap stopped moving on a film whose sound track held a .braw's PCM and
    /// then a phone's AAC. That needs a window to see; this holds what prevents it.
    @Test func noSoundTrackHoldsTwoFormats() async throws {
        let folder = try TemporaryFolder()
        let plain = folder.url.appendingPathComponent("pcm.mov")
        try await TestClips.write(to: plain, frames: 60, width: 64, height: 36, fps: 30, sound: [0.4, 0.2])
        // The same two channels at the same rate, as AAC: an export of the clip.
        var source = Film(rate: FrameRate(30, 1), size: FrameSize(width: 64, height: 36))
        try source.apply(.append(try await openClip(plain), start: 0, count: 60))
        let out = try TemporaryFolder()
        let packed = out.url.appendingPathComponent("aac.mp4")
        try await export(source, to: packed, meter: SoundMeter())

        let pcm = try await openClip(plain), aac = try await openClip(packed)
        var film = Film(rate: FrameRate(30, 1), size: FrameSize(width: 64, height: 36))
        // No crossfades, so that the scenes would follow each other on one track.
        try film.apply(.levels(.off))
        for (clip, start) in [(pcm, 0), (aac, 10), (pcm, 20)] { try film.apply(.append(clip, start: start, count: 30)) }
        let composed = try await composition(for: film)
        var held: [Set<String>] = []
        for track in composed.composition.tracks(withMediaType: .audio) {
            held.append(Set(track.segments.filter { !$0.isEmpty }.compactMap { $0.sourceURL?.lastPathComponent }))
        }
        #expect(held.count == 2 && held.allSatisfy { $0.count == 1 }, "\(held)")
    }

    private func sound(of url: URL) async throws -> (left: [Float], right: [Float]) {
        let asset = AVURLAsset(url: url)
        let track = try await asset.loadTracks(withMediaType: .audio)[0]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: soundOutput)
        reader.add(output)
        reader.startReading()
        var left: [Float] = [], right: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard buffer.numSamples > 0 else { continue }
            let sides = try stereo(buffer)
            left += sides.left
            right += sides.right
        }
        return (left, right)
    }
}
}
