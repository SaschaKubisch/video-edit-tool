import Accelerate
import Foundation

// Loudness after ITU-R BS.1770-4 and the true peak, on 48 kHz stereo.
//
// A source is kept as slices of 100 ms. A gating block of 400 ms with its 75% overlap is four
// slices in a row, so the loudness of any stretch comes from the slices without reading the
// sound again.

let soundRate = 48000
let sliceSamples = soundRate / 10
/// The short blocks of a slice, 5 ms each, from which the limiter's curve is worked out.
let blockSamples = soundRate / 200
let sliceBlocks = sliceSamples / blockSamples

/// One slice of 100 ms of a source.
public struct Slice: Equatable, Sendable {
    /// Mean square after the K weighting, left and right added.
    public let energy: Double
    /// Largest absolute value between the samples too (4 times oversampled), 1 is full scale.
    public let peak: Float
    /// Of each short block of the slice: x its energy as above, y its peak. Eight bytes a
    /// block, about 6 MB for an hour.
    let blocks: [SIMD2<Float>]
}

private let gateFloor = -70.0

public func lufs(ofEnergy energy: Double) -> Double { -0.691 + 10 * log10(energy) }
private func energy(ofLufs loudness: Double) -> Double { pow(10, (loudness + 0.691) / 10) }

/// The energies of the gating blocks of slices that follow each other.
func gatingBlocks(_ slices: [Double]) -> [Double] {
    guard slices.count >= 4 else { return [] }
    return (0...(slices.count - 4)).map { (slices[$0] + slices[$0 + 1] + slices[$0 + 2] + slices[$0 + 3]) / 4 }
}

/// The gated integrated loudness of blocks, each with its own power factor. Nil when no block
/// is above the absolute gate: silence, or less than 400 ms.
func integratedLoudness(_ blocks: [(energy: Double, factor: Double)]) -> Double? {
    let floor = energy(ofLufs: gateFloor)
    var sum = 0.0, count = 0
    for block in blocks where block.energy * block.factor > floor {
        sum += block.energy * block.factor
        count += 1
    }
    guard count > 0 else { return nil }
    // Ten LU under the loudness of what passed the first gate.
    let relative = sum / Double(count) / 10
    var gatedSum = 0.0, gatedCount = 0
    for block in blocks where block.energy * block.factor > max(floor, relative) {
        gatedSum += block.energy * block.factor
        gatedCount += 1
    }
    return gatedCount > 0 ? lufs(ofEnergy: gatedSum / Double(gatedCount)) : nil
}

/// The taps of the interpolator: a sinc under a Kaiser window, one row for each of the three
/// places between two samples.
private let phaseTaps = 48
private let phases: [[Float]] = (1..<4).map { phase in
    func bessel(_ x: Double) -> Double {
        var sum = 1.0, term = 1.0
        for k in 1...30 {
            term *= (x / 2 / Double(k)) * (x / 2 / Double(k))
            sum += term
        }
        return sum
    }
    let beta = 8.0, half = Double(phaseTaps) / 2
    var taps = (0..<phaseTaps).map { index -> Double in
        let x = Double(index) - half + 1 - Double(phase) / 4
        let window = bessel(beta * max(0, 1 - (x / half) * (x / half)).squareRoot()) / bessel(beta)
        return sin(.pi * x) / (.pi * x) * window
    }
    let sum = taps.reduce(0, +)
    taps = taps.map { $0 / sum }
    return taps.map(Float.init)
}

/// Takes stereo sound in order, in pieces of any length, and gives its slices.
struct SliceMeter {
    /// The two filters of BS.1770 at 48 kHz: a shelf, then a high pass.
    private static let weighting: [Double] = [
        1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
        1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621,
    ]

    /// One filter stage. Not Apple's vector filter: its result depends on where the buffer
    /// lies, and two measurements of one file then differ.
    private struct Stage {
        var first = 0.0, second = 0.0

        mutating func next(_ value: Double, _ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) -> Double {
            let result = b0 * value + first
            first = b1 * value - a1 * result + second
            second = b2 * value - a2 * result
            return result
        }
    }

    private struct Channel {
        var shelf = Stage(), highPass = Stage()
        /// The samples the interpolator still needs.
        var history = [Float](repeating: 0, count: phaseTaps - 1)
    }

    private var channels = [Channel(), Channel()]
    /// The K-weighted samples of the part being measured, left and right.
    private var weighted: [[Double]] = [[], []]
    private var filled = 0
    private var sum = 0.0
    private var peak: Float = 0
    /// Sums of squares and peaks until the slice is closed.
    private var squares = [Double](repeating: 0, count: sliceBlocks)
    private var blocks = [SIMD2<Float>](repeating: .zero, count: sliceBlocks)
    /// The peak of a sample belongs to the slice it is in; the interpolator is half its
    /// length behind, which at most moves a peak at an edge into the next slice too.
    private(set) var slices: [Slice] = []

    /// `left` and `right` have one length.
    mutating func add(_ left: [Float], _ right: [Float]) {
        var at = 0
        while at < left.count {
            let count = min(left.count - at, sliceSamples - filled)
            for (index, samples) in [left, right].enumerated() {
                measure(Array(samples[at..<at + count]), channel: index)
            }
            // The two sides' squares of one sample together, so that the order of the
            // additions is the same however the sound was cut into buffers.
            for offset in 0..<count {
                let square = weighted[0][offset] * weighted[0][offset] + weighted[1][offset] * weighted[1][offset]
                squares[(filled + offset) / blockSamples] += square
                sum += square
            }
            filled += count
            at += count
            if filled == sliceSamples { close() }
        }
    }

    /// The last slice, when at least half of one is there.
    mutating func finish() {
        if filled >= sliceSamples / 2 { close() }
    }

    private mutating func close() {
        for index in blocks.indices {
            let length = min(max(filled - index * blockSamples, 0), blockSamples)
            if length > 0 { blocks[index].x = Float(squares[index] / Double(length)) }
        }
        slices.append(Slice(energy: sum / Double(filled), peak: peak, blocks: blocks))
        (filled, sum, peak) = (0, 0, 0)
        blocks = [SIMD2<Float>](repeating: .zero, count: sliceBlocks)
        squares = [Double](repeating: 0, count: sliceBlocks)
    }

    /// The parts of `count` samples from the slice's fill on that lie in one short block each.
    private func parts(_ count: Int) -> [(block: Int, from: Int, length: Int)] {
        var result: [(Int, Int, Int)] = [], at = 0
        while at < count {
            let place = filled + at
            let length = min(count - at, blockSamples - place % blockSamples)
            result.append((place / blockSamples, at, length))
            at += length
        }
        return result
    }

    private mutating func measure(_ samples: [Float], channel: Int) {
        let count = samples.count
        var state = channels[channel]
        let w = Self.weighting
        var values = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let shelved = state.shelf.next(Double(samples[index]), w[0], w[1], w[2], w[3], w[4])
            values[index] = state.highPass.next(shelved, w[5], w[6], w[7], w[8], w[9])
        }
        weighted[channel] = values
        let parts = parts(count)

        func largest(of values: [Float]) {
            values.withUnsafeBufferPointer { all in
                for part in parts {
                    var found: Float = 0
                    vDSP_maxmgv(all.baseAddress! + part.from, 1, &found, vDSP_Length(part.length))
                    blocks[part.block].y = max(blocks[part.block].y, found)
                    peak = max(peak, found)
                }
            }
        }
        largest(of: samples)
        let padded = state.history + samples
        var between = [Float](repeating: 0, count: count)
        for taps in phases {
            vDSP_conv(padded, 1, taps, 1, &between, 1, vDSP_Length(count), vDSP_Length(phaseTaps))
            largest(of: between)
        }
        state.history = Array(padded.suffix(phaseTaps - 1))
        channels[channel] = state
    }
}
