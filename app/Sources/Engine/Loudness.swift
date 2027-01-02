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
///
/// A slice is filtered only when it is whole. Apple's vector filter gives results that differ
/// in the last bits with the lengths it is called with, and a reader's buffers vary; so two
/// measurements of one file would not be the same.
struct SliceMeter {
    /// The two filters of BS.1770 at 48 kHz: a shelf, then a high pass.
    private static let weighting: [Float] = [
        1.53512485958697, -2.69169618940638, 1.19839281085285, -1.69065929318241, 0.73248077421585,
        1.0, -2.0, 1.0, -1.99004745483398, 0.99007225036621,
    ]

    private struct Channel {
        var first = [Float](repeating: 0, count: 2), middle = [Float](repeating: 0, count: 2)
        var last = [Float](repeating: 0, count: 2)
        /// The samples the interpolator still needs.
        var history = [Float](repeating: 0, count: phaseTaps - 1)
        /// The samples of the slice so far.
        var waiting: [Float] = []
    }

    private var channels = [Channel(), Channel()]
    /// The peak of a sample belongs to the slice it is in; the interpolator is half its
    /// length behind, which at most moves a peak at an edge into the next block too.
    private(set) var slices: [Slice] = []

    /// `left` and `right` have one length.
    mutating func add(_ left: [Float], _ right: [Float]) {
        var at = 0
        while at < left.count {
            let count = min(left.count - at, sliceSamples - channels[0].waiting.count)
            channels[0].waiting += left[at..<at + count]
            channels[1].waiting += right[at..<at + count]
            at += count
            if channels[0].waiting.count == sliceSamples { close() }
        }
    }

    /// The last slice, when at least half of one is there.
    mutating func finish() {
        if channels[0].waiting.count >= sliceSamples / 2 { close() }
    }

    private mutating func close() {
        let filled = channels[0].waiting.count
        var squares = [Double](repeating: 0, count: sliceBlocks)
        var blocks = [SIMD2<Float>](repeating: .zero, count: sliceBlocks)
        var sum = 0.0
        var peak: Float = 0
        let used = (filled + blockSamples - 1) / blockSamples
        func length(_ block: Int) -> vDSP_Length { vDSP_Length(min(filled - block * blockSamples, blockSamples)) }
        for index in channels.indices {
            let samples = channels[index].waiting
            var state = channels[index]
            // vDSP_deq22 wants the two samples before the block at the front.
            var input = state.first + samples
            var middle = state.middle + [Float](repeating: 0, count: filled)
            var output = state.last + [Float](repeating: 0, count: filled)
            Array(Self.weighting[0..<5]).withUnsafeBufferPointer {
                vDSP_deq22(&input, 1, $0.baseAddress!, &middle, 1, vDSP_Length(filled))
            }
            Array(Self.weighting[5..<10]).withUnsafeBufferPointer {
                vDSP_deq22(&middle, 1, $0.baseAddress!, &output, 1, vDSP_Length(filled))
            }
            output.withUnsafeBufferPointer { all in
                for block in 0..<used {
                    var square: Float = 0
                    vDSP_svesq(all.baseAddress! + 2 + block * blockSamples, 1, &square, length(block))
                    squares[block] += Double(square)
                    sum += Double(square)
                }
            }
            func largest(of values: [Float]) {
                values.withUnsafeBufferPointer { all in
                    for block in 0..<used {
                        var found: Float = 0
                        vDSP_maxmgv(all.baseAddress! + block * blockSamples, 1, &found, length(block))
                        blocks[block].y = max(blocks[block].y, found)
                        peak = max(peak, found)
                    }
                }
            }
            largest(of: samples)
            let padded = state.history + samples
            var between = [Float](repeating: 0, count: filled)
            for taps in phases {
                vDSP_conv(padded, 1, taps, 1, &between, 1, vDSP_Length(filled), vDSP_Length(phaseTaps))
                largest(of: between)
            }
            state.first = Array(input.suffix(2))
            state.middle = Array(middle.suffix(2))
            state.last = Array(output.suffix(2))
            state.history = Array(padded.suffix(phaseTaps - 1))
            state.waiting.removeAll(keepingCapacity: true)
            channels[index] = state
        }
        for block in 0..<used { blocks[block].x = Float(squares[block] / Double(length(block))) }
        slices.append(Slice(energy: sum / Double(filled), peak: peak, blocks: blocks))
    }
}
