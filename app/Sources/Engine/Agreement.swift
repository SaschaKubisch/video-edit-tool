import Accelerate
import Foundation

// Whether a recording holds a clip's sound. The camera sound is cut into pieces of 4 s and each
// piece is looked for in the recording on its own, near a place where the sound as a whole fits.
// Pieces of a recording that was taken with the clip find the same offset; pieces of any other
// land anywhere.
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
/// The places of a recording looked at, and the rate at which they are searched for.
private let placesLookedAt = 3
private let searchRate = matchRate / 2

/// How many of the clip's pieces found one offset in a recording.
public struct Agreement: Equatable, Sendable {
    /// Pieces that agree on `seconds`.
    public let agreeing: Int
    /// Pieces that could be looked for: those the recording reaches.
    public let pieces: Int
    /// The offset they agree on, audio time minus video time; nil without pieces.
    public let seconds: Double?

    public static let none = Agreement(agreeing: 0, pieces: 0, seconds: nil)

    var share: Double { pieces > 0 ? Double(agreeing) / Double(pieces) : 0 }
}

// The limits come from two folders of real recordings (ticket 0030's report): pairs that belong
// together agree in 4 of 6 pieces or more, mostly in nearly all. Others agree in few pieces of
// many, but among hundreds of pairs some reach 2 of 3, 2 of 4 or 3 of 6 by chance.

/// Enough for the one recording that the clip's name, or length and order, point to, at the
/// place where the whole sound fits best.
func agreesWithTheExpected(_ found: Agreement) -> Bool { found.agreeing >= 2 && found.share >= 0.5 }

/// Enough for a recording or a place picked out of many: a chance is taken many times there.
func agreesAmongMany(_ found: Agreement) -> Bool { found.agreeing >= 4 && found.share >= 0.75 }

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

/// The power of two that a transform of at least `count` samples needs.
private func sizeNeeded(_ count: Int) -> vDSP_Length {
    var log2n = vDSP_Length(1)
    while 1 << log2n < count { log2n += 1 }
    return log2n
}

private func transform(_ real: inout [Float], _ imaginary: inout [Float], _ log2n: vDSP_Length, _ direction: Int) {
    let setup = fftSetup(log2n)
    real.withUnsafeMutableBufferPointer { r in
        imaginary.withUnsafeMutableBufferPointer { i in
            var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft_zip(setup, &split, 1, log2n, FFTDirection(direction))
        }
    }
}

private struct Transform { var real, imaginary: [Float] }

private func transformed(_ signal: [Float], _ log2n: vDSP_Length) -> Transform {
    var real = signal + [Float](repeating: 0, count: (1 << log2n) - signal.count)
    var imaginary = [Float](repeating: 0, count: 1 << log2n)
    transform(&real, &imaginary, log2n, kFFTDirection_Forward)
    return Transform(real: real, imaginary: imaginary)
}

/// A recording as it is searched, at `searchRate`. Every clip compared with it needs its
/// transform, which is made once for each size and kept.
final class Searched: @unchecked Sendable {
    let sound: [Float]
    private let lock = NSLock()
    private var made: [vDSP_Length: Transform] = [:]

    init(_ sound: [Float]) { self.sound = sound }

    /// How many transforms of the recording have been made.
    var transforms: Int { lock.withLock { made.count } }

    fileprivate func transform(_ log2n: vDSP_Length) -> Transform {
        lock.withLock {
            if let found = made[log2n] { return found }
            let found = transformed(sound, log2n)
            made[log2n] = found
            return found
        }
    }
}

/// The correlation of `piece` with `signal`, with every frequency brought to the same strength
/// (GCC-PHAT). Index `piece.count - 1 + lag` pairs `piece[n]` with `signal[n + lag]`.
private func whitened(_ signal: [Float], _ piece: [Float]) -> [Float] {
    let count = signal.count + piece.count - 1
    return whitened(transformed(signal, sizeNeeded(count)), piece, count: count)
}

private func whitened(_ signal: Transform, _ piece: [Float], count: Int) -> [Float] {
    let log2n = sizeNeeded(count)
    let size = 1 << log2n
    var ar = signal.real, ai = signal.imaginary
    // Not `reversed()`: the unoptimised build goes through it element by element.
    var br = piece
    vDSP.reverse(&br)
    br += [Float](repeating: 0, count: size - piece.count)
    var bi = [Float](repeating: 0, count: size)
    transform(&br, &bi, log2n, kFFTDirection_Forward)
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
    transform(&real, &imaginary, log2n, kFFTDirection_Inverse)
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

/// Half the rate: enough to say where to look, at half the work. Both are high-passed.
func halved(_ sound: [Float]) -> [Float] {
    guard sound.count >= 2 else { return [] }
    var result = [Float](repeating: 0, count: sound.count / 2)
    vDSP_desamp(sound, 2, [Float(0.5), 0.5], &result, vDSP_Length(result.count), 2)
    return result
}

private func leastOverlap(_ a: Int, _ b: Int, rate: Double) -> Int {
    max(1, min(Int(leastOverlapSeconds * rate), min(a, b) / 2))
}

/// The places, in seconds of audio time minus video time, at which the camera sound as a whole
/// fits the recording best, the best first; no two so close that the pieces would search the
/// same stretch. Both sounds are given at `searchRate`, so that a recording much longer than the
/// clip is searched everywhere.
func fittingPlaces(camera: [Float], recording prepared: Searched) -> [Double] {
    let recording = prepared.sound
    guard !camera.isEmpty, !recording.isEmpty, !silent(camera), !silent(recording) else { return [] }
    let count = recording.count + camera.count - 1
    let full = whitened(prepared.transform(sizeNeeded(count)), camera, count: count)
    let zero = camera.count - 1
    // As for the whole sound (Correlation.swift): a place must leave enough overlapping.
    let least = leastOverlap(camera.count, recording.count, rate: searchRate)
    let low = max(0, zero + least - camera.count), high = min(full.count - 1, zero + recording.count - least)
    guard high >= low else { return [] }
    var within = Array(full[low...high])
    var places: [Double] = []
    let apart = Int(pieceReach * searchRate)
    while places.count < placesLookedAt {
        let (index, value) = vDSP.indexOfMaximum(within)
        guard value > 0 else { break }
        places.append(Double(low + Int(index) - zero) / searchRate)
        let same = max(0, Int(index) - apart)..<min(within.count, Int(index) + apart)
        within.replaceSubrange(same, with: repeatElement(0, count: same.count))
    }
    return places
}

func fittingPlaces(camera: [Float], recording: [Float]) -> [Double] {
    fittingPlaces(camera: camera, recording: Searched(recording))
}

/// The agreement of the pieces of `camera` near `place` of `recording`. Both are high-passed, at
/// `matchRate`; the recording starts at its first sample. With `onlyAmongMany` it gives up,
/// and returns nothing, as soon as the pieces can no longer agree enough for that.
func pieceAgreement(camera: [Float], recording: [Float], near place: Double, onlyAmongMany: Bool = false) -> Agreement {
    let length = Int(pieceSeconds * matchRate)
    let count = (camera.count + Int(shortPiece * matchRate)) / length
    guard count > 0, !recording.isEmpty, !silent(camera), !silent(recording) else { return .none }
    let coarse = Int((place * matchRate).rounded())
    let reach = Int(pieceReach * matchRate), slack = Int(shortPiece * matchRate)
    let reached = (0..<count).filter { index in
        let there = index * length + coarse
        return there >= -slack && there + min(length, camera.count - index * length) <= recording.count + slack
    }
    let needed = (1...max(1, reached.count)).first {
        agreesAmongMany(Agreement(agreeing: $0, pieces: reached.count, seconds: nil))
    }
    if onlyAmongMany, needed == nil || reached.isEmpty { return .none }

    var offsets: [Double] = []
    var group: [Double] = []
    let expected = Double(coarse) / matchRate
    for (done, index) in reached.enumerated() {
        if onlyAmongMany, let needed, group.count + reached.count - done < needed { return .none }
        let start = index * length
        let piece = Array(camera[start..<min(start + length, camera.count)])
        let there = start + coarse
        let from = max(0, there - reach), to = min(recording.count, there + piece.count + reach)
        guard to - from >= piece.count - slack else { continue }
        var window = Array(recording[from..<to])
        if window.count < piece.count { window += [Float](repeating: 0, count: piece.count - window.count) }
        guard !silent(piece), !silent(window),
              let lag = bestLag(piece, in: window, 0...window.count - piece.count) else { continue }
        offsets.append((Double(from - start) + lag) / matchRate)

        // The largest group of pieces around one of their offsets; of equally large ones, the one
        // nearest to where the whole sound fits.
        group = []
        for centre in offsets {
            let near = offsets.filter { abs($0 - centre) <= agreeSeconds }
            if near.count > group.count
                || near.count == group.count && abs(centre - expected) < abs((group.first ?? .infinity) - expected) {
                group = [centre] + near.filter { $0 != centre }
            }
        }
    }
    guard !group.isEmpty else { return .none }
    let sorted = group.sorted()
    let middle = sorted.count / 2
    let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    return Agreement(agreeing: group.count, pieces: offsets.count, seconds: median)
}

/// The recording searched everywhere: the agreement at the place where the whole sound fits
/// best, or at one of the next best where only that one agrees enough.
func pieceAgreement(camera: [Float], recording: [Float], places: [Double]) -> Agreement {
    guard let best = places.first else { return .none }
    let first = pieceAgreement(camera: camera, recording: recording, near: best)
    if agreesAmongMany(first) { return first }
    for place in places.dropFirst() {
        let other = pieceAgreement(camera: camera, recording: recording, near: place, onlyAmongMany: true)
        if agreesAmongMany(other) { return other }
    }
    return first
}

func pieceAgreement(camera: [Float], recording: [Float]) -> Agreement {
    pieceAgreement(camera: camera, recording: recording,
                   places: fittingPlaces(camera: halved(camera), recording: halved(recording)))
}
