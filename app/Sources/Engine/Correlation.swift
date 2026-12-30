import Accelerate
import Foundation

// How two recordings of the same scene are compared: the signal work of the Python tool's
// matcher.py, ported. All sound here is mono at `matchRate`.
//
// The loops over samples are Accelerate's: the app is built without optimisation, where a
// plain loop over a minute of sound takes seconds.

let matchRate = 16000.0
private let envelopeSeconds = 0.02
private let refineSeconds = 0.1
/// How many separate rough peaks the sound itself is asked about.
private let roughPeaks = 5
/// From this normalised height on, a peak of the sound itself is the same sound in both, and
/// may overrule the rhythm. On real clips chance peaks stayed below 0.014 and true ones that
/// decided were 0.11 and 0.23.
private let commonSound = 0.05

/// Onset strength per 20 ms: the rises of the logarithm of the level, with the mean taken
/// off. Steady noise gives about zero, claps and knocks stand out at any loudness.
func onsets(_ sound: [Float]) -> [Double] {
    let window = Int(matchRate * envelopeSeconds)
    let count = sound.count / window
    guard count >= 2 else { return [] }
    let level = sound.withUnsafeBufferPointer { samples in
        (0..<count).map { index in
            var mean: Float = 0
            vDSP_meamgv(samples.baseAddress! + index * window, 1, &mean, vDSP_Length(window))
            return Double(mean)
        }
    }
    let floor = 1e-3 * max(level.max() ?? 0, 1e-9)
    let logged = level.map { log($0 + floor) }
    let rises = (1..<count).map { max(logged[$0] - logged[$0 - 1], 0) }
    let mean = rises.reduce(0, +) / Double(rises.count)
    return rises.map { $0 - mean }
}

/// The full convolution of `a` and `b`, through the Fourier transform.
private func convolve(_ a: [Double], _ b: [Double]) -> [Double] {
    let count = a.count + b.count - 1
    var log2n = vDSP_Length(1)
    while 1 << log2n < count { log2n += 1 }
    let size = 1 << log2n
    let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))!
    defer { vDSP_destroy_fftsetupD(setup) }
    func transform(_ real: inout [Double], _ imaginary: inout [Double], _ direction: Int) {
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2n, FFTDirection(direction))
            }
        }
    }
    var ar = a + [Double](repeating: 0, count: size - a.count), ai = [Double](repeating: 0, count: size)
    var br = b + [Double](repeating: 0, count: size - b.count), bi = [Double](repeating: 0, count: size)
    transform(&ar, &ai, kFFTDirection_Forward)
    transform(&br, &bi, kFFTDirection_Forward)
    var real = [Double](repeating: 0, count: size), imaginary = [Double](repeating: 0, count: size)
    ar.withUnsafeMutableBufferPointer { ar in
        ai.withUnsafeMutableBufferPointer { ai in
            br.withUnsafeMutableBufferPointer { br in
                bi.withUnsafeMutableBufferPointer { bi in
                    real.withUnsafeMutableBufferPointer { r in
                        imaginary.withUnsafeMutableBufferPointer { i in
                            var x = DSPDoubleSplitComplex(realp: ar.baseAddress!, imagp: ai.baseAddress!)
                            var y = DSPDoubleSplitComplex(realp: br.baseAddress!, imagp: bi.baseAddress!)
                            var product = DSPDoubleSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                            vDSP_zvmulD(&x, 1, &y, 1, &product, 1, vDSP_Length(size), 1)
                        }
                    }
                }
            }
        }
    }
    transform(&real, &imaginary, kFFTDirection_Inverse)
    return vDSP.divide(Array(real[0..<count]), Double(size))
}

private func norm(_ values: [Double]) -> Double { vDSP.sumOfSquares(values).squareRoot() }

/// The normalised cross-correlation of two onset tracks, nil when one of them holds nothing.
/// Index `zero + lag` pairs `a[n]` with `b[n + lag]`.
private func correlation(_ a: [Double], _ b: [Double]) -> (values: [Double], zero: Int)? {
    let na = norm(a), nb = norm(b)
    guard na > 0, nb > 0 else { return nil }
    return (convolve(vDSP.divide(b, nb), vDSP.divide(Array(a.reversed()), na)), a.count - 1)
}

/// How alike two recordings are, from 0 to 1.
func similarity(_ camera: [Float], _ recording: [Float]) -> Double {
    guard let found = correlation(onsets(camera), onsets(recording)) else { return 0 }
    return min(max(found.values.max() ?? 0, 0), 1)
}

/// A Butterworth high-pass of order 4 at 500 Hz, run once from silence: wind and rumble go.
private func highPassed(_ sound: [Float]) -> [Double] {
    let w = 2 * Double.pi * 500 / matchRate
    var coefficients: [Double] = []
    for q in [1 / (2 * cos(Double.pi / 8)), 1 / (2 * cos(3 * Double.pi / 8))] {
        let alpha = sin(w) / (2 * q), a0 = 1 + alpha
        let b0 = (1 + cos(w)) / 2 / a0, b1 = -(1 + cos(w)) / a0, b2 = b0
        let a1 = -2 * cos(w) / a0, a2 = (1 - alpha) / a0
        coefficients += [b0, b1, b2, a1, a2]
    }
    var filter = vDSP.Biquad(coefficients: coefficients, channelCount: 1, sectionCount: 2, ofType: Double.self)!
    let values = filter.apply(input: vDSP.floatToDouble(sound))
    return vDSP.add(-vDSP.mean(values), values)
}

/// The highest local maxima of `values`, highest first. A maximum within `apart` of a higher
/// one counts as the same peak.
private func peaks(of values: [Double], apart: Int, count: Int) -> [Int] {
    let maxima = values.indices.filter { index in
        (index == 0 || values[index] > values[index - 1]) && (index == values.count - 1 || values[index] >= values[index + 1])
    }
    var found: [Int] = []
    for index in maxima.sorted(by: { values[$0] > values[$1] }) where found.allSatisfy({ abs($0 - index) > apart }) {
        found.append(index)
        if found.count == count { break }
    }
    return found
}

/// The offset between the camera's sound and a recording, in seconds: audio time minus video
/// time. Positive: the same event is later in the recording. Nil when either side holds
/// nothing to compare, where the Python tool gave 0.
///
/// First the highest separate peaks of the onset tracks' correlation. Then the high-passed
/// sound within 0.1 s of each. Its highest peak wins when it is `commonSound` high; else the
/// peak near the highest rough one stays, as in the Python tool, which looks nowhere else.
/// Placed between two samples by a parabola.
func findOffset(camera: [Float], recording: [Float]) -> Double? {
    guard let coarse = correlation(onsets(camera), onsets(recording)), coarse.values.count >= 2 else { return nil }
    let video = highPassed(camera), audio = highPassed(recording)
    let nv = norm(video), na = norm(audio)
    guard nv > 0, na > 0 else { return nil }
    let full = convolve(vDSP.divide(audio, na), vDSP.divide(Array(video.reversed()), nv))
    let zero = video.count - 1
    let half = Int(refineSeconds * matchRate) + Int(envelopeSeconds * matchRate)
    let apart = Int((Double(half) / (envelopeSeconds * matchRate)).rounded())

    var first: Int?, best: Int?
    var roughest = 0.0
    for (rank, rough) in peaks(of: coarse.values, apart: apart, count: roughPeaks).enumerated() {
        let lag = Int((Double(rough - coarse.zero) * envelopeSeconds * matchRate).rounded())
        if rank == 0 { roughest = Double(lag) / matchRate }
        let low = max(1, zero + lag - half), high = min(full.count - 2, zero + lag + half)
        guard high > low else { continue }
        var here = low
        for index in low...high where full[index] > full[here] { here = index }
        if rank == 0 { first = here }
        if best.map({ full[here] > full[$0] }) ?? true { best = here }
    }
    if let found = best, let rhythm = first, full[found] < commonSound { best = rhythm }
    guard let peak = best else { return roughest }
    let y0 = full[peak - 1], y1 = full[peak], y2 = full[peak + 1]
    let bend = y0 - 2 * y1 + y2
    let delta = bend != 0 ? min(max(0.5 * (y0 - y2) / bend, -1), 1) : 0
    return (Double(peak - zero) + delta) / matchRate
}
