import Foundation

/// Generated camera sound and recordings with sharp events at known times, so that an offset
/// can be measured and checked.
public enum TestRecordings {
    /// Noise with a clap at each of the given seconds. The clap is the same for the same
    /// `clap` seed, so two tracks hear the same event; the noise follows `seed`.
    public static func claps(at times: [Double], seconds: Double, rate: Int = 48000, loudness: Double = 0.8,
                             noise: Double = 0.01, seed: UInt64 = 1, clap: UInt64 = 123) -> [Float] {
        var random = Random(seed)
        var track = (0..<Int(seconds * Double(rate))).map { _ in Float(random.next() * noise) }
        var shape = Random(clap)
        let burst = (0..<rate / 25).map { Float(shape.next() * exp(-Double($0) / (0.008 * Double(rate))) * loudness) }
        for time in times {
            let first = Int((time * Double(rate)).rounded())
            guard first >= 0, first + burst.count <= track.count else { continue }
            for index in burst.indices { track[first + index] = max(-1, min(1, track[first + index] + burst[index])) }
        }
        return track
    }

    /// A tone of 480 Hz between two times of an otherwise silent track.
    public static func tone(seconds: Double, from: Double, to: Double, rate: Int = 48000,
                            loudness: Double = 0.5) -> [Float] {
        (0..<Int(seconds * Double(rate))).map { index in
            let time = Double(index) / Double(rate)
            return time >= from && time < to ? Float(sin(time * 2 * .pi * 480) * loudness) : 0
        }
    }

    /// A mono 16-bit WAV file.
    public static func write(_ track: [Float], to url: URL, rate: Int = 48000) throws {
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func number(_ value: Int, bytes: Int) {
            for index in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
        }
        text("RIFF"); number(36 + track.count * 2, bytes: 4); text("WAVE")
        text("fmt "); number(16, bytes: 4); number(1, bytes: 2); number(1, bytes: 2)
        number(rate, bytes: 4); number(rate * 2, bytes: 4); number(2, bytes: 2); number(16, bytes: 2)
        text("data"); number(track.count * 2, bytes: 4)
        for value in track { number(Int(max(-1, min(1, value)) * 32767), bytes: 2) }
        try data.write(to: url)
    }

    private struct Random {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed }

        /// Between -1 and 1 (SplitMix64).
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 52) - 1
        }
    }
}
