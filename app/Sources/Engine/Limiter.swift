import Foundation

// The film's gain and its look-ahead limiter, as the Python tool levels a film (loudness.py,
// level_film): one gain brings the whole film to the target, a limiter takes the peaks, and
// the gain before the limiter is corrected for what the limiter takes away.
//
// The limiter is not a processor in the export. It is a curve of gains over film time, one
// point every 5 ms with straight lines between them, worked out from the measured blocks. A
// sample's gain depends on its place in the film alone, so the viewer, also after a jump, and
// the export multiply by the same numbers, and sounds that overlap are turned down together.

/// What the sounding scenes put into each short block of the film, before the film's gain.
struct FilmBlocks {
    /// Mean square after the K weighting, with fades and scene gains.
    var energy: [Float]
    /// No sample between the samples of the block can be larger: the scenes' peaks added.
    var peak: [Float]
    /// The film in samples.
    let total: Int

    init(total: Int) {
        self.total = total
        let count = (total + blockSamples - 1) / blockSamples
        energy = [Float](repeating: 0, count: count)
        peak = energy
    }

    /// A limiter gives back half of what it took in about 35 ms.
    private static let release = Float(1 - exp(-Double(blockSamples) / Double(soundRate) / 0.05))

    /// The limiter's points, the first at film sample 0, for a film gain `gain`. Empty when
    /// nothing reaches over `ceiling`.
    ///
    /// A point holds what both blocks beside it need, so the line over a block never lies
    /// above what the block needs, and the way down takes the 5 ms before it: the look-ahead.
    /// The way up is slower, as a limiter's release.
    func curve(gain: Float, ceiling: Float) -> [Float] {
        guard peak.contains(where: { $0 * gain > ceiling }) else { return [] }
        var points = [Float](repeating: 1, count: peak.count + 1)
        var before: Float = 1, last: Float = 1
        for point in points.indices {
            let reached = point < peak.count ? peak[point] * gain : 0
            let here = reached > ceiling ? ceiling / reached : 1
            var back = last + (1 - last) * Self.release
            // All the way back, so that what needs nothing is left exactly as it was.
            if back > 0.999 { back = 1 }
            last = min(before, here, back)
            points[point] = last
            before = here
        }
        return points
    }

    /// The integrated loudness the film has with this gain and this curve.
    func loudness(gain: Double, curve: [Float]) -> Double? {
        let perSlot = sliceBlocks
        var slots = [Double](repeating: 0, count: total / sliceSamples)
        let power = gain * gain / Double(perSlot)
        for slot in slots.indices {
            var sum = 0.0
            for block in slot * perSlot..<(slot + 1) * perSlot {
                var square: Float = 1
                if !curve.isEmpty {
                    let from = curve[block], to = curve[block + 1]
                    square = (from * from + from * to + to * to) / 3
                }
                sum += Double(energy[block] * square)
            }
            slots[slot] = sum * power
        }
        return integratedLoudness(gatingBlocks(slots).map { ($0, 1) })
    }

    /// The most a film is turned up, in dB.
    static let mostGain = 60.0

    /// The film's gain in dB and its curve, so that the limited film has `target`. A film
    /// with nothing above the gate is left as it is.
    func levelled(target: Double, ceiling: Float) -> (gain: Double, curve: [Float], loudness: Double?) {
        guard let unchanged = loudness(gain: 1, curve: []) else { return (0, [], nil) }
        var gain = min(max(target - unchanged, -80), Self.mostGain)
        var best: (gain: Double, curve: [Float], loudness: Double?) = (0, [], nil)
        var last: (gain: Double, loudness: Double)?
        // How much of a change of the gain the limiter lets through.
        var slope = 1.0
        for _ in 0..<40 {
            let linear = pow(10, gain / 20)
            let points = curve(gain: Float(linear), ceiling: ceiling)
            guard let now = loudness(gain: linear, curve: points) else { break }
            let miss = target - now
            if best.loudness.map({ abs(miss) < abs(target - $0) }) ?? true { best = (gain, points, now) }
            if abs(miss) <= 0.02 { break }
            if let last, abs(gain - last.gain) > 1e-6 {
                slope = min(1, max(0.05, (now - last.loudness) / (gain - last.gain)))
            }
            last = (gain, now)
            let next = min(max(gain + miss / slope, -80), Self.mostGain)
            if next == gain { break }
            gain = next
        }
        return best
    }
}
