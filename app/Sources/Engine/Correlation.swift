import Accelerate
import Foundation

// How two recordings of the same scene are compared: the signal work of the Python tool's
// matcher.py, ported. All sound here is mono at `matchRate`.
//
// The loops over samples are Accelerate's: the app is built without optimisation, where a
// plain loop over a minute of sound takes seconds.

let matchRate = 16000.0
private let envelopeSeconds = 0.02
/// A recording and a clip that were taken together share at least this much, or half of the
/// shorter of the two where that is less.
let leastOverlapSeconds = 10.0
/// Peaks of the sound closer than this are one peak.
private let samePeakSeconds = 0.05
/// How many times the next peak the highest one must be for its offset to count as clear. On
/// real clips, offsets that nothing else confirmed reached 1.4 times the next; 61 of 67
/// confirmed ones were above 2.
private let clearPeak = 2.0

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

/// The full convolution of `a` and `b`, through the Fourier transform. `whitened` brings every
/// frequency of the product to the same strength and keeps only its phase.
private func convolve(_ a: [Double], _ b: [Double], whitened: Bool = false) -> [Double] {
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
    if whitened {
        let strength = vDSP.add(1e-12, vDSP.hypot(real, imaginary))
        real = vDSP.divide(real, strength)
        imaginary = vDSP.divide(imaginary, strength)
    }
    transform(&real, &imaginary, kFFTDirection_Inverse)
    return vDSP.divide(Array(real[0..<count]), Double(size))
}

/// `Array(values.reversed())`, which the unoptimised build does element by element.
private func reversed(_ values: [Double]) -> [Double] {
    var result = values
    vDSP.reverse(&result)
    return result
}

private func norm(_ values: [Double]) -> Double { vDSP.sumOfSquares(values).squareRoot() }

/// The normalised cross-correlation of two onset tracks, nil when one of them holds nothing.
/// Index `zero + lag` pairs `a[n]` with `b[n + lag]`.
private func correlation(_ a: [Double], _ b: [Double]) -> (values: [Double], zero: Int)? {
    let na = norm(a), nb = norm(b)
    guard na > 0, nb > 0 else { return nil }
    return (convolve(vDSP.divide(b, nb), vDSP.divide(reversed(a), na)), a.count - 1)
}

/// How alike two recordings are, from 0 to 1.
func similarity(_ camera: [Float], _ recording: [Float]) -> Double {
    guard let found = correlation(onsets(camera), onsets(recording)) else { return 0 }
    return min(max(found.values.max() ?? 0, 0), 1)
}

/// A Butterworth high-pass of order 4 at 500 Hz, run once from silence: wind and rumble go.
func highPassed(_ sound: [Float]) -> [Double] {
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

/// An offset in seconds, and whether its peak stands out from all other places.
struct FoundOffset {
    let seconds: Double
    let isClear: Bool
}

/// The offset between the camera's sound and a recording, in seconds: audio time minus video
/// time. Positive: the same event is later in the recording. Nil when either side holds
/// nothing to compare, where the Python tool gave 0.
///
/// The high-passed sounds are compared with every frequency given the same weight (GCC-PHAT),
/// so that one loud moment does not outweigh the rest. The highest place wins, among those
/// that leave enough of the two overlapping, placed between two samples by a parabola. The
/// Python tool instead looks where the rhythm of the two fits best.
func offsetPeak(camera: [Float], recording: [Float]) -> FoundOffset? {
    guard camera.count >= 2, recording.count >= 2 else { return nil }
    let video = highPassed(camera), audio = highPassed(recording)
    let nv = norm(video), na = norm(audio)
    guard nv > 0, na > 0 else { return nil }
    let full = convolve(vDSP.divide(audio, na), vDSP.divide(reversed(video), nv), whitened: true)
    let zero = video.count - 1
    let least = max(1, min(Int(leastOverlapSeconds * matchRate), min(video.count, audio.count) / 2))
    // The lags with that much overlap are one stretch of `full`.
    let low = max(1, zero + least - video.count), high = min(full.count - 2, zero + audio.count - least)
    guard high >= low else { return nil }
    var within = Array(full[low...high])
    let peak = low + Int(vDSP.indexOfMaximum(within).0)
    guard full[peak] > 0 else { return nil }
    let apart = Int(samePeakSeconds * matchRate)
    let same = max(0, peak - low - apart + 1)..<min(within.count, peak - low + apart)
    within.replaceSubrange(same, with: repeatElement(0, count: same.count))
    let next = max(vDSP.maximum(within), 0)

    let y0 = full[peak - 1], y1 = full[peak], y2 = full[peak + 1]
    let bend = y0 - 2 * y1 + y2
    let delta = bend != 0 ? min(max(0.5 * (y0 - y2) / bend, -1), 1) : 0
    return FoundOffset(seconds: (Double(peak - zero) + delta) / matchRate, isClear: y1 >= clearPeak * next)
}

func findOffset(camera: [Float], recording: [Float]) -> Double? {
    offsetPeak(camera: camera, recording: recording)?.seconds
}
