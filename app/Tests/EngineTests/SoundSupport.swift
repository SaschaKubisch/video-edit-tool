import AVFoundation
import TestClips
@testable import Engine

let rate48 = 48000

/// A small clip whose camera sound is `track`, one channel at 48 kHz.
func sounding(_ folder: TemporaryFolder, _ name: String, _ track: [Float], fps: Int = 25,
              frames: Int? = nil) async throws -> Clip {
    let url = folder.url.appendingPathComponent(name)
    try await TestClips.write(to: url, frames: frames ?? track.count * fps / rate48, width: 64, height: 36, fps: fps,
                              track: track)
    return try await openClip(url)
}

func level(_ value: Float, seconds: Double) -> [Float] { Array(repeating: value, count: Int(seconds * Double(rate48))) }

/// The film's sound as the export writes it, before the encoder: both sides.
func mixedSound(_ film: Film, meter: SoundMeter = SoundMeter()) async throws -> (left: [Float], right: [Float], plan: SoundPlan) {
    let composed = try await composition(for: film)
    try await meter.measure(composed.sound)
    let mix = await meter.mix(for: composed.sound)
    nonisolated(unsafe) var taken = try await SoundMixer(composed, mix: mix)  // used on that thread only
    return try await onOwnThread {
        var left: [Float] = [], right: [Float] = []
        while let (start, samples) = try taken.next() {
            precondition(Int(start) == left.count, "blocks follow each other")
            for index in 0..<samples.count / 2 {
                left.append(samples[index * 2])
                right.append(samples[index * 2 + 1])
            }
        }
        return (left, right, composed.sound)
    }
}

/// The largest step from one sample to the next.
func jump(_ samples: [Float]) -> Float { zip(samples.dropFirst(), samples).map { abs($0 - $1) }.max() ?? 0 }

extension SoundLevels {
    /// Cuts and fades without levelling, so that samples keep their size.
    static func fades(crossfade: Double = 0.5, fadeIn: Double = 0, fadeOut: Double = 0) -> SoundLevels {
        var levels = SoundLevels.off
        (levels.crossfade, levels.fadeIn, levels.fadeOut) = (crossfade, fadeIn, fadeOut)
        return levels
    }
}
