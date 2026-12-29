import Accelerate
import Foundation

// How two recordings of the same scene are compared: the signal work of the Python tool's
// matcher.py, ported. All sound here is mono at `matchRate`.

let matchRate = 16000.0
private let envelopeSeconds = 0.02
private let refineSeconds = 0.1

/// Onset strength per 20 ms: the rises of the logarithm of the level, with the mean taken
/// off. Steady noise gives about zero, claps and knocks stand out at any loudness.
func onsets(_ sound: [Float]) -> [Double] {
    let window = Int(matchRate * envelopeSeconds)
    let count = sound.count / window
    guard count >= 2 else { return [] }
    let level = (0..<count).map { index in
        sound[index * window..<(index + 1) * window].reduce(0.0) { $0 + Double(abs($1)) } / Double(window)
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
    for i in 0..<size {
        let real = ar[i] * br[i] - ai[i] * bi[i]
        ai[i] = ar[i] * bi[i] + ai[i] * br[i]
        ar[i] = real
    }
    transform(&ar, &ai, kFFTDirection_Inverse)
    return ar[0..<count].map { $0 / Double(size) }
}

private func norm(_ values: [Double]) -> Double { values.reduce(0) { $0 + $1 * $1 }.squareRoot() }

/// The normalised cross-correlation of two onset tracks, nil when one of them holds nothing.
/// Index `zero + lag` pairs `a[n]` with `b[n + lag]`.
private func correlation(_ a: [Double], _ b: [Double]) -> (values: [Double], zero: Int)? {
    let na = norm(a), nb = norm(b)
    guard na > 0, nb > 0 else { return nil }
    return (convolve(b.map { $0 / nb }, a.reversed().map { $0 / na }), a.count - 1)
}

/// How alike two recordings are, from 0 to 1.
func similarity(_ camera: [Float], _ recording: [Float]) -> Double {
    guard let found = correlation(onsets(camera), onsets(recording)) else { return 0 }
    return min(max(found.values.max() ?? 0, 0), 1)
}

/// A Butterworth high-pass of order 4 at 500 Hz, run once from silence: wind and rumble go.
private func highPassed(_ sound: [Float]) -> [Double] {
    var values = sound.map(Double.init)
    let w = 2 * Double.pi * 500 / matchRate
    for q in [1 / (2 * cos(Double.pi / 8)), 1 / (2 * cos(3 * Double.pi / 8))] {
        let alpha = sin(w) / (2 * q), a0 = 1 + alpha
        let b0 = (1 + cos(w)) / 2 / a0, b1 = -(1 + cos(w)) / a0, b2 = b0
        let a1 = -2 * cos(w) / a0, a2 = (1 - alpha) / a0
        var one = 0.0, two = 0.0
        for index in values.indices {
            let input = values[index]
            let output = b0 * input + one
            one = b1 * input - a1 * output + two
            two = b2 * input - a2 * output
            values[index] = output
        }
    }
    let mean = values.reduce(0, +) / Double(max(values.count, 1))
    return values.map { $0 - mean }
}

/// The offset between the camera's sound and a recording, in seconds: audio time minus video
/// time. Positive: the same event is later in the recording. Nil when either side holds
/// nothing to compare, where the Python tool gave 0.
///
/// First the lag between the onset tracks, then the peak of the high-passed sound within
/// 0.1 s of it, placed between two samples by a parabola.
func findOffset(camera: [Float], recording: [Float]) -> Double? {
    guard let coarse = correlation(onsets(camera), onsets(recording)), coarse.values.count >= 2 else { return nil }
    var best = 0
    for index in coarse.values.indices where coarse.values[index] > coarse.values[best] { best = index }
    let lag = Int((Double(best - coarse.zero) * envelopeSeconds * matchRate).rounded())

    let video = highPassed(camera), audio = highPassed(recording)
    let nv = norm(video), na = norm(audio)
    guard nv > 0, na > 0 else { return nil }
    let full = convolve(audio.map { $0 / na }, video.reversed().map { $0 / nv })
    let zero = video.count - 1
    let half = Int(refineSeconds * matchRate) + Int(envelopeSeconds * matchRate)
    let low = max(1, zero + lag - half), high = min(full.count - 2, zero + lag + half)
    guard high > low else { return Double(lag) / matchRate }
    var peak = low
    for index in low...high where full[index] > full[peak] { peak = index }
    let y0 = full[peak - 1], y1 = full[peak], y2 = full[peak + 1]
    let bend = y0 - 2 * y1 + y2
    let delta = bend != 0 ? min(max(0.5 * (y0 - y2) / bend, -1), 1) : 0
    return (Double(peak - zero) + delta) / matchRate
}
