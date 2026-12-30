import Accelerate

/// Where the sound of one file best matches another, and how well.
public struct SoundAgreement: Sendable {
    /// Seconds by which the sound of `file` is later than that of `recording`, within 50 ms.
    public let shift: Double
    /// The normalised correlation at that shift, 1 for the same sound.
    public let likeness: Double
}

/// Compares `seconds` of `file`, from `fileStart`, with the stretch of `recording` from
/// `start`. A file that carries the recording at exactly that place has its best agreement
/// at a shift of 0. For the check on real clips. Both files are only read.
public func soundAgreement(of file: URL, at fileStart: Double = 0, with recording: URL, from start: Double,
                           seconds: Double) async throws -> SoundAgreement {
    let a = vDSP.floatToDouble(try await monoSound(of: file, from: fileStart, seconds: seconds))
    let b = vDSP.floatToDouble(try await monoSound(of: recording, from: start, seconds: seconds))
    let norm = (vDSP.sumOfSquares(a) * vDSP.sumOfSquares(b)).squareRoot()
    var best = SoundAgreement(shift: 0, likeness: 0)
    guard norm > 0 else { return best }
    let most = Int(0.05 * matchRate)
    a.withUnsafeBufferPointer { a in
        b.withUnsafeBufferPointer { b in
            for lag in -most...most {
                let first = max(0, lag), end = min(a.count, b.count + lag)
                guard end > first else { continue }
                var both = 0.0
                vDSP_dotprD(a.baseAddress! + first, 1, b.baseAddress! + first - lag, 1, &both, vDSP_Length(end - first))
                if both / norm > best.likeness {
                    best = SoundAgreement(shift: Double(lag) / matchRate, likeness: both / norm)
                }
            }
        }
    }
    return best
}
