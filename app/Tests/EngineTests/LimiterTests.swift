import AVFoundation
import Testing
import TestClips
@testable import Engine

/// Quiet sound that comes and goes as speech does, with clicks of one period at 3 kHz
/// near full scale: about -35 LUFS with peaks near 0 dB, as real camera sound can be.
func peaky(seconds: Double, seed: UInt64 = 3, noise: Float = 0.014, click: Float = 0.97) -> [Float] {
    var state = seed, low: Float = 0
    return (0..<Int(seconds * 48000)).map { index in
        state = state &* 6364136223846793005 &+ 1
        let white = Float(Int(state >> 40) % 2001 - 1000) / 1000
        low += 0.25 * (white - low)
        let speech = low * noise * Float(0.35 + 0.65 * abs(sin(Double(index) * .pi / 11_000)))
        let into = index % 48000 - 23_992
        return into >= 0 && into < 16 ? click * Float(sin(Double(into) * .pi / 8)) : speech
    }
}

extension OneAtATime {
struct LimiterTests {
    /// The film of these clips, not levelled by hand in any way, at the starting values
    /// without film fades.
    private func film(_ clips: [(Clip, Int, Int)], crossfade: Double = 0.5) throws -> Film {
        var film = Film(rate: FrameRate(25, 1), size: FrameSize(width: 64, height: 36))
        var levels = SoundLevels()
        (levels.fadeIn, levels.fadeOut, levels.crossfade) = (0, 0, crossfade)
        try film.apply(.levels(levels))
        for (clip, start, count) in clips { try film.apply(.append(clip, start: start, count: count)) }
        return film
    }

    private func sixteen(_ folder: TemporaryFolder, _ name: String, _ wave: [Float]) async throws -> Clip {
        let url = folder.url.appendingPathComponent(name)
        try await TestClips.write(to: url, frames: wave.count / 1920, width: 64, height: 36, fps: 25,
                                  track: wave, trackChannels: 16)
        return try await openClip(url)
    }

    @Test(arguments: ["one clip", "a crossfade over clicks", "sixteen channels", "a loud scene beside a quiet one"])
    func peakySoundReachesTheTargetUnderThePeakLimit(kind: String) async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let quiet = try await sounding(folder, "quiet.mov", peaky(seconds: 8))
        let clips: [(Clip, Int, Int)]
        switch kind {
        case "one clip": clips = [(quiet, 0, 200)]
        case "a crossfade over clicks":
            // A click half a second into the file's second 3, right on the cut.
            let other = try await sounding(folder, "other.mov", peaky(seconds: 8, seed: 9))
            clips = [(quiet, 0, 88), (other, 12, 100)]
        case "sixteen channels":
            let many = try await sixteen(folder, "many.mov", peaky(seconds: 8, seed: 5))
            clips = [(many, 0, 88), (quiet, 12, 100)]
        default:
            let loud = try await sounding(folder, "loud.mov", peaky(seconds: 8, seed: 11, noise: 0.6))
            clips = [(loud, 0, 100), (quiet, 12, 100)]
        }
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film(clips), to: target, meter: SoundMeter())

        let before = try reference(quiet.url)
        let found = try reference(target)
        print(String(format: "limiter: %@: source %.2f LUFS %.2f dBTP, file %.2f LUFS %.2f dBTP",
                     kind, before.lufs, before.peak, found.lufs, found.peak))
        #expect(abs(found.lufs + 14) <= 0.5, "\(found.lufs) LUFS")
        #expect(found.peak <= -1, "\(found.peak) dBTP")
    }

    /// Two peaky scenes with a crossfade over their clicks.
    private func crossfaded(_ folder: TemporaryFolder) async throws -> Film {
        let a = try await sounding(folder, "a.mov", peaky(seconds: 8))
        let b = try await sounding(folder, "b.mov", peaky(seconds: 8, seed: 9))
        return try film([(a, 0, 88), (b, 12, 100)])
    }

    /// A start inside a reduction, as after a jump: the gain of a sample depends on its place
    /// alone. The clicks lie half a second into each second.
    @MainActor @Test func theViewerStartingInsideAReductionHearsWhatTheExportWrites() async throws {
        let folder = try TemporaryFolder()
        let film = try await crossfaded(folder)
        let meter = SoundMeter()
        let exported = try await mixedSound(film, meter: meter)
        let composed = try await composition(for: film)
        let mix = await meter.mix(for: composed.sound)
        let start = rate48 + 24_000
        #expect(mix.limiter[start / blockSamples] < 0.5, "reading starts where much is taken")

        let heard = Heard2(composed.sound.tracks.count, count: exported.left.count)
        let audioMix = try #require(composed.audioMix(mix, heard: heard.take))
        nonisolated(unsafe) let reading = (composed.composition, audioMix)
        try await onOwnThread {
            let reader = try AVAssetReader(asset: reading.0)
            let output = AVAssetReaderAudioMixOutput(audioTracks: reading.0.tracks(withMediaType: .audio),
                                                     audioSettings: soundOutput)
            output.audioMix = reading.1
            reader.timeRange = CMTimeRange(start: CMTime(value: CMTimeValue(start), timescale: 48000),
                                           duration: .positiveInfinity)
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? Failure("cannot read") }
            while output.copyNextSampleBuffer() != nil {}
        }
        let off = heard.difference(from: exported.left, exported.right)
        print("limiter: a reader from inside a reduction, \(off.compared) samples, largest difference \(off.most)")
        #expect(off.compared > (exported.left.count - start) * 9 / 10)
        #expect(off.most < 0.0005)

        // And a player that jumps there.
        let after = Heard2(composed.sound.tracks.count, count: exported.left.count)
        let item = composed.playerItem(mix: mix)
        item.audioMix = composed.audioMix(mix, heard: after.take)
        let player = AVPlayer(playerItem: item)
        player.volume = 0
        await player.seek(to: CMTime(value: CMTimeValue(start), timescale: 48000), toleranceBefore: .zero,
                          toleranceAfter: .zero)
        player.play()
        let end = ContinuousClock.now + .seconds(20)
        while player.currentTime().seconds < composed.duration.seconds - 0.05, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
        }
        player.pause()
        let jumped = after.difference(from: exported.left, exported.right)
        print("limiter: a player after a jump there, \(jumped.compared) samples, largest difference \(jumped.most)")
        #expect(jumped.compared > (exported.left.count - start) * 8 / 10)
        #expect(jumped.most < 0.0005)
    }

    @Test func noSamplePassesTheCeilingAndTheCurveMovesSmoothly() async throws {
        let folder = try TemporaryFolder()
        let film = try await crossfaded(folder)
        let meter = SoundMeter()
        let sound = try await mixedSound(film, meter: meter)
        let points = await meter.mix(for: sound.plan).limiter

        // Half a dB under the limit of -1 dB.
        let ceiling = Float(pow(10, -1.5 / 20.0))
        let most = max(sound.left.map(abs).max()!, sound.right.map(abs).max()!)
        #expect(most <= ceiling * 1.0001, "\(most) over \(ceiling)")
        #expect(points.min()! < 0.5)
        // A straight line over 5 ms between two points: no step of the gain from one sample
        // to the next is larger than one part in 240.
        let step = zip(points.dropFirst(), points).map { abs($0 - $1) }.max()! / Float(blockSamples)
        #expect(step <= 1 / Float(blockSamples), "\(step)")
        // Up again no faster than a release of 50 ms.
        let up = zip(points.dropFirst(), points).map { $0.0 - $0.1 }.max()!
        #expect(up <= 1 - exp(-0.1) + 0.001, "\(up)")
    }

    /// Where nothing reaches the ceiling, the sound is the same to the bit as without the
    /// limiter.
    @Test func aSceneThatNeedsNoReductionIsLeftAsItIs() async throws {
        let folder = try TemporaryFolder()
        let a = try await sounding(folder, "a.mov", peaky(seconds: 4))
        // Far quieter than the first, and turned up by 12 dB only beside it: nothing to take.
        let soft = try await sounding(folder, "soft.mov", level(0.002, seconds: 4))
        let composed = try await composition(for: film([(a, 0, 100), (soft, 0, 100)], crossfade: 0))
        let meter = SoundMeter()
        try await meter.measure(composed.sound)
        let mix = await meter.mix(for: composed.sound)
        var without = mix
        without.limiter = []
        func mixed(_ mix: SoundMix) async throws -> [Float] {
            nonisolated(unsafe) var mixer = try await SoundMixer(composed, mix: mix)  // used on that thread only
            return try await onOwnThread {
                var all: [Float] = []
                while let (_, samples) = try mixer.next() { all += samples }
                return all
            }
        }
        let limited = try await mixed(mix), bare = try await mixed(without)

        #expect(limited[0..<4 * rate48 * 2] != bare[0..<4 * rate48 * 2], "the first scene is limited")
        #expect(limited[(9 * rate48 / 2 * 2)...] == bare[(9 * rate48 / 2 * 2)...])
    }

    /// For any peaks: a point is never above what either block beside it needs, so no line
    /// between two points is.
    @Test func theCurveNeverLiesAboveWhatABlockNeeds() {
        var blocks = FilmBlocks(total: 4000 * blockSamples)
        var state: UInt64 = 5
        for index in blocks.peak.indices {
            state = state &* 6364136223846793005 &+ 1
            blocks.peak[index] = state >> 60 == 0 ? Float(state >> 40 % 4000) / 1000 : 0.1
        }
        let points = blocks.curve(gain: 1, ceiling: 0.8)
        #expect(points.count == blocks.peak.count + 1)
        for (index, peak) in blocks.peak.enumerated() {
            #expect(max(points[index], points[index + 1]) * peak <= 0.8 * 1.00001, "block \(index)")
        }
        #expect(blocks.curve(gain: 0.01, ceiling: 0.8).isEmpty, "nothing to take, no curve")
    }
}
}
