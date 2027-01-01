import Foundation
import simd

/// The conversion from Blackmagic Film generation 5 to ARRI LogC (version 3, EI 800), from
/// the two makers' published formulas, so that ARRI's Rec.709 LUT can be used on Blackmagic
/// footage.
///
/// Sources:
/// - Blackmagic Design, "Blackmagic Generation 5 Color Science", Technical Reference, May
///   2021 (installed with Blackmagic RAW under SDK/Documents): the curve and the primaries.
/// - H. Brendel, ARRI, "ALEXA Log C Curve - Usage in VFX", 9 March 2017,
///   https://www.arri.com/resource/blob/31918/66f56e6abb6e5b6553929edf9aa7483e/2017-03-alexa-logc-curve-in-vfx-data.pdf
///   : the curve for exposure values at EI 800 and the ALEXA Wide Gamut matrices.
public enum ArriConversion {
    // Blackmagic Film Generation 5.
    static let a = 0.08692876065491224, b = 0.005494072432257808, c = 0.5300133392291939
    static let d = 8.283605932402494, e = 0.09246575342465753, linearCut = 0.005

    /// Linear light (18% grey is 0.18) of a Blackmagic Film value.
    public static func linear(blackmagicFilm value: Double) -> Double {
        value < d * linearCut + e ? (value - e) / d : exp((value - c) / a) - b
    }

    public static func blackmagicFilm(linear x: Double) -> Double {
        x < linearCut ? d * x + e : a * log(x + b) + c
    }

    /// ARRI LogC of an exposure value at EI 800. The EI is the one ARRI's Rec.709 look is
    /// most used with and that ARRI suggests where no other is named.
    public static func logC(linear x: Double) -> Double {
        x > 0.010591 ? 0.247190 * log10(5.555556 * x + 0.052272) + 0.385537 : 5.367655 * x + 0.092809
    }

    /// Blackmagic Wide Gamut RGB to CIE XYZ (Blackmagic), by rows.
    static let blackmagicToXYZ = double3x3(rows: [
        SIMD3(0.606530, 0.220408, 0.123479),
        SIMD3(0.267989, 0.832731, -0.100720),
        SIMD3(-0.029442, -0.086611, 1.204861),
    ])
    /// CIE XYZ to ALEXA Wide Gamut RGB (ARRI), by rows. Both use a D65 white.
    static let xyzToArri = double3x3(rows: [
        SIMD3(1.789066, -0.482534, -0.200076),
        SIMD3(-0.639849, 1.396400, 0.194432),
        SIMD3(-0.041532, 0.082335, 0.878868),
    ])
    static let gamut = xyzToArri * blackmagicToXYZ

    /// A decoded Blackmagic Film pixel as the same light in ARRI LogC.
    public static func logC(blackmagic rgb: SIMD3<Double>) -> SIMD3<Double> {
        let light = gamut * SIMD3(linear(blackmagicFilm: rgb.x), linear(blackmagicFilm: rgb.y),
                                  linear(blackmagicFilm: rgb.z))
        return SIMD3(logC(linear: light.x), logC(linear: light.y), logC(linear: light.z))
    }

    /// The points on each axis of the combined LUT. Measured against doing the two steps one
    /// after the other (`LookTests`): 33 points are visibly off in places, 65 are not.
    public static let points = 65

    /// Both steps in one LUT. `rec709` is ARRI's LogC to Rec.709 LUT.
    public static func combined(with rec709: Cube, points: Int = points) -> Cube {
        var values: [SIMD3<Float>] = []
        values.reserveCapacity(points * points * points)
        let step = 1 / Double(points - 1)
        for blue in 0..<points {
            for green in 0..<points {
                for red in 0..<points {
                    let log = logC(blackmagic: SIMD3(Double(red), Double(green), Double(blue)) * step)
                    values.append(rec709.sample(SIMD3<Float>(Float(log.x), Float(log.y), Float(log.z))))
                }
            }
        }
        return Cube(size: points, values: values)
    }
}
