import Foundation
import simd

/// A 3D LUT from a .cube file. Values are stored red fastest, then green, then blue.
public struct Cube: Sendable, Equatable {
    public let size: Int
    public let values: [SIMD3<Float>]

    /// CIColorCube accepts inputCubeDimension 2...128 (read from the filter's attributes).
    public static let maxSize = 128

    public init(text: String) throws {
        var size = 0
        var values: [SIMD3<Float>] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            let numbers = parts.compactMap { Float($0) }
            if numbers.count == parts.count {
                guard numbers.count == 3 else { throw Failure("cube line \(index + 1): expected 3 numbers") }
                values.append(SIMD3(numbers[0], numbers[1], numbers[2]))
                continue
            }
            let arguments = parts.dropFirst().compactMap { Float($0) }
            switch parts[0] {
            case "TITLE", "BMD_TITLE": continue
            case "LUT_3D_SIZE":
                guard parts.count == 2, let n = Int(parts[1]), (2...Cube.maxSize).contains(n) else {
                    throw Failure("cube: LUT_3D_SIZE must be 2...\(Cube.maxSize)")
                }
                size = n
            // Only the 0...1 input range is supported; anything else is refused rather than misread.
            case "DOMAIN_MIN" where arguments == [0, 0, 0]: continue
            case "DOMAIN_MAX" where arguments == [1, 1, 1]: continue
            case "LUT_3D_INPUT_RANGE" where arguments == [0, 1]: continue
            default: throw Failure("cube line \(index + 1): unsupported \(line)")
            }
        }
        guard size > 0 else { throw Failure("cube: no LUT_3D_SIZE") }
        guard values.count == size * size * size else {
            throw Failure("cube: \(values.count) entries, expected \(size * size * size)")
        }
        self.size = size
        self.values = values
    }

    public init(contentsOf url: URL) throws {
        try self.init(text: String(contentsOf: url, encoding: .utf8))
    }

    /// RGBA float32, the layout CIColorCube takes.
    public var data: Data {
        var out: [Float] = []
        out.reserveCapacity(values.count * 4)
        for v in values { out += [v.x, v.y, v.z, 1] }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Trilinear lookup, used to check what Core Image produced.
    public func sample(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let p = simd_clamp(rgb, .zero, .one) * Float(size - 1)
        let lo = SIMD3<Int>(Int(p.x), Int(p.y), Int(p.z))
        let f = p - SIMD3(Float(lo.x), Float(lo.y), Float(lo.z))
        var sum = SIMD3<Float>.zero
        for corner in 0..<8 {
            var index = 0, stride = 1
            var weight: Float = 1
            for axis in 0..<3 {
                let up = (corner >> axis) & 1
                index += min(lo[axis] + up, size - 1) * stride
                stride *= size
                weight *= up == 1 ? f[axis] : 1 - f[axis]
            }
            sum += values[index] * weight
        }
        return sum
    }
}
