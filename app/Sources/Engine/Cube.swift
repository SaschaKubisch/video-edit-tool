import Foundation
import simd

/// A 3D LUT: `size` points on each axis, red changing fastest.
public struct Cube: Sendable, Equatable {
    public let size: Int
    public let values: [SIMD3<Float>]

    /// The largest size Core Image's colour cube takes.
    public static let maxSize = 128

    public init(size: Int, values: [SIMD3<Float>]) {
        self.size = size
        self.values = values
    }

    /// A `.cube` file. Only an input range of 0 to 1: anything else would give a wrong
    /// picture, so it is refused.
    public init(cube text: String) throws {
        var size = 0
        var values: [SIMD3<Float>] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            if let colour = triple(parts) {
                values.append(colour)
                continue
            }
            let arguments = parts.dropFirst().compactMap { Float($0) }
            switch parts[0] {
            case "TITLE", "BMD_TITLE": continue
            case "LUT_3D_SIZE":
                guard parts.count == 2, let n = Int(parts[1]), (2...Cube.maxSize).contains(n) else {
                    throw Failure("the size of the LUT is not from 2 to \(Cube.maxSize)")
                }
                size = n
            case "DOMAIN_MIN" where arguments == [0, 0, 0]: continue
            case "DOMAIN_MAX" where arguments == [1, 1, 1]: continue
            case "LUT_3D_INPUT_RANGE" where arguments == [0, 1]: continue
            default: throw Failure("line \(index + 1) is not supported: \(line)")
            }
        }
        try self.init(checked: size, values)
    }

    /// DaVinci Resolve's `.dat`: a line `3DLUTSIZE n`, then the colours with blue changing
    /// fastest, as ffmpeg's `lut3d` reads it.
    public init(dat text: String) throws {
        var size = 0
        var read: [SIMD3<Float>] = []
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let parts = raw.split(whereSeparator: \.isWhitespace)
            if parts.isEmpty || parts[0].hasPrefix("#") { continue }
            if let colour = triple(parts) {
                read.append(colour)
            } else if parts.count == 2, parts[0] == "3DLUTSIZE", let n = Int(parts[1]), (2...Cube.maxSize).contains(n) {
                size = n
            } else {
                throw Failure("line \(index + 1) is not supported")
            }
        }
        self = try Cube(checked: size, read).redFastest()
    }

    private init(checked size: Int, _ values: [SIMD3<Float>]) throws {
        guard size > 0 else { throw Failure("the file names no size of a 3D LUT") }
        guard values.count == size * size * size else {
            throw Failure("the file holds \(values.count) colours, not \(size * size * size)")
        }
        self.init(size: size, values: values)
    }

    /// The same table read with blue fastest, turned into one with red fastest.
    private func redFastest() -> Cube {
        var turned = values
        for red in 0..<size {
            for green in 0..<size {
                for blue in 0..<size {
                    turned[(blue * size + green) * size + red] = values[(red * size + green) * size + blue]
                }
            }
        }
        return Cube(size: size, values: turned)
    }

    /// The colour the LUT gives, interpolated between its eight nearest points.
    public func sample(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let p = simd_clamp(rgb, .zero, .one) * Float(size - 1)
        let low = SIMD3<Int>(Int(p.x), Int(p.y), Int(p.z))
        let part = p - SIMD3(Float(low.x), Float(low.y), Float(low.z))
        var sum = SIMD3<Float>.zero
        for corner in 0..<8 {
            var index = 0, stride = 1
            var weight: Float = 1
            for axis in 0..<3 {
                let up = (corner >> axis) & 1
                index += min(low[axis] + up, size - 1) * stride
                stride *= size
                weight *= up == 1 ? part[axis] : 1 - part[axis]
            }
            sum += values[index] * weight
        }
        return sum
    }

    /// RGBA of 32-bit floats, as `CIColorCube` takes it.
    var data: Data {
        var out: [Float] = []
        out.reserveCapacity(values.count * 4)
        for value in values { out += [value.x, value.y, value.z, 1] }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

private func triple(_ parts: [Substring]) -> SIMD3<Float>? {
    guard parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]),
          r.isFinite, g.isFinite, b.isFinite else { return nil }
    return SIMD3(r, g, b)
}
