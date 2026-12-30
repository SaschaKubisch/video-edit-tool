import Accelerate
import Foundation

// Whether a recording holds a clip's sound. The camera sound is cut into pieces of 4 s and each
// piece is looked for in the recording on its own. Pieces of a recording that was taken with
// the clip find the same offset; pieces of any other land anywhere.
//
// The work is done in single precision: a search of all recordings takes many transforms.

let pieceSeconds = 4.0
/// Pieces whose offsets are this close agree.
private let agreeSeconds = 0.05
/// How far around the offset of the whole sound each piece is looked for, either way.
private let pieceReach = 4.0
/// A clip's sound that ends this much short of a last whole piece still has that piece:
/// decoded sound is often a few samples short of the clip's length.
private let shortPiece = 0.1

/// How many of the clip's pieces found one offset in a recording.
public struct Agreement: Equatable, Sendable {
    /// Pieces that agree on `seconds`.
    public let agreeing: Int
    /// Pieces that could be looked for: those the recording reaches.
    public let pieces: Int
    /// The offset they agree on, audio time minus video time; nil without pieces.
    public let seconds: Double?

    public static let none = Agreement(agreeing: 0, pieces: 0, seconds: nil)
}

private let setupLock = NSLock()
/// Made once for each size and only read after that.
nonisolated(unsafe) private var setups: [vDSP_Length: FFTSetup] = [:]

private func fftSetup(_ log2n: vDSP_Length) -> FFTSetup {
    setupLock.withLock {
        if let made = setups[log2n] { return made }
        let made = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        setups[log2n] = made
        return made
    }
}

/// The correlation of `piece` with `signal`, with every frequency brought to the same strength
/// (GCC-PHAT). Index `piece.count - 1 + lag` pairs `piece[n]` with `signal[n + lag]`.
private func whitened(_ signal: [Float], _ piece: [Float]) -> [Float] {
    let count = signal.count + piece.count - 1
    var log2n = vDSP_Length(1)
    while 1 << log2n < count { log2n += 1 }
    let size = 1 << log2n
    let setup = fftSetup(log2n)
    func transform(_ real: inout [Float], _ imaginary: inout [Float], _ direction: Int) {
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(direction))
            }
        }
    }
    var ar = signal + [Float](repeating: 0, count: size - signal.count)
    var ai = [Float](repeating: 0, count: size)
    var br = Array(piece.reversed()) + [Float](repeating: 0, count: size - piece.count)
    var bi = [Float](repeating: 0, count: size)
    transform(&ar, &ai, kFFTDirection_Forward)
    transform(&br, &bi, kFFTDirection_Forward)
    var real = [Float](repeating: 0, count: size), imaginary = [Float](repeating: 0, count: size)
    ar.withUnsafeMutableBufferPointer { ar in
        ai.withUnsafeMutableBufferPointer { ai in
            br.withUnsafeMutableBufferPointer { br in
                bi.withUnsafeMutableBufferPointer { bi in
                    real.withUnsafeMutableBufferPointer { r in
                        imaginary.withUnsafeMutableBufferPointer { i in
                            var x = DSPSplitComplex(realp: ar.baseAddress!, imagp: ai.baseAddress!)
                            var y = DSPSplitComplex(realp: br.baseAddress!, imagp: bi.baseAddress!)
                            var product = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                            vDSP_zvmul(&x, 1, &y, 1, &product, 1, vDSP_Length(size), 1)
                        }
                    }
                }
            }
        }
    }
    let strength = vDSP.add(1e-9, vDSP.hypot(real, imaginary))
    real = vDSP.divide(real, strength)
    imaginary = vDSP.divide(imaginary, strength)
    transform(&real, &imaginary, kFFTDirection_Inverse)
    return Array(real[0..<count])
}

/// The lag in `lags` at which `piece` fits `signal` best, placed between two samples by a
/// parabola; nil when nothing stands above zero.
private func bestLag(_ piece: [Float], in signal: [Float], _ lags: ClosedRange<Int>) -> Double? {
    let full = whitened(signal, piece)
    let zero = piece.count - 1
    let low = max(0, zero + lags.lowerBound), high = min(full.count - 1, zero + lags.upperBound)
    guard high >= low else { return nil }
    let peak = low + Int(vDSP.indexOfMaximum(full[low...high]).0)
    guard full[peak] > 0 else { return nil }
    var delta: Float = 0
    if peak > 0, peak < full.count - 1 {
        let bend = full[peak - 1] - 2 * full[peak] + full[peak + 1]
        if bend != 0 { delta = min(max(0.5 * (full[peak - 1] - full[peak + 1]) / bend, -1), 1) }
    }
    return Double(peak - zero) + Double(delta)
}

private func silent(_ sound: [Float]) -> Bool { vDSP.sumOfSquares(sound) == 0 }

/// The agreement of the pieces of `camera` in `recording`. Both are high-passed, at `matchRate`.
/// The whole camera sound is first looked for in the whole recording, so that a recording much
/// longer than the clip is searched everywhere; each piece is then looked for near that place.
func pieceAgreement(camera: [Float], recording: [Float]) -> Agreement {
    let length = Int(pieceSeconds * matchRate)
    let count = (camera.count + Int(shortPiece * matchRate)) / length
    guard count > 0, !recording.isEmpty, !silent(camera), !silent(recording) else { return .none }
    // As for the whole sound (Correlation.swift): a place must leave enough overlapping.
    let least = max(1, min(Int(leastOverlapSeconds * matchRate), min(camera.count, recording.count) / 2))
    guard let whole = bestLag(camera, in: recording, least - camera.count...recording.count - least)
    else { return .none }
    let coarse = Int(whole.rounded())

    var offsets: [Double] = []
    let reach = Int(pieceReach * matchRate), slack = Int(shortPiece * matchRate)
    for index in 0..<count {
        let start = index * length
        let piece = Array(camera[start..<min(start + length, camera.count)])
        let there = start + coarse
        guard there >= -slack, there + piece.count <= recording.count + slack else { continue }
        let from = max(0, there - reach), to = min(recording.count, there + piece.count + reach)
        guard to - from >= piece.count - slack else { continue }
        var window = Array(recording[from..<to])
        if window.count < piece.count { window += [Float](repeating: 0, count: piece.count - window.count) }
        guard !silent(piece), !silent(window),
              let lag = bestLag(piece, in: window, 0...window.count - piece.count) else { continue }
        offsets.append((Double(from - start) + lag) / matchRate)
    }

    // The largest group of pieces around one of their offsets; of equally large ones, the one
    // nearest to where the whole sound fits.
    let expected = Double(coarse) / matchRate
    var group: [Double] = []
    for centre in offsets {
        let near = offsets.filter { abs($0 - centre) <= agreeSeconds }
        if near.count > group.count
            || near.count == group.count && abs(centre - expected) < abs((group.first ?? .infinity) - expected) {
            group = [centre] + near.filter { $0 != centre }
        }
    }
    guard !group.isEmpty else { return .none }
    let sorted = group.sorted()
    let middle = sorted.count / 2
    let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    return Agreement(agreeing: group.count, pieces: offsets.count, seconds: median)
}
