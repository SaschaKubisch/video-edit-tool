import AVFoundation
import CoreText

extension TestClips {
    /// Colours of the patches of a generated screen recording, from the left.
    public static let patches = [SIMD3(200, 40, 40), SIMD3(40, 160, 70), SIMD3(50, 90, 200), SIMD3(230, 200, 60)]

    /// The patches' places as parts of the picture: x, y from the top, width, height.
    public static func patchPlaces(_ index: Int) -> CGRect {
        CGRect(x: 0.30 + 0.11 * Double(index), y: 0.76, width: 0.08, height: 0.12)
    }

    /// What a screen recording looks like: a window with small text, patches of known
    /// colours, the frame's number (`numberCells`) and a tone as its own sound. H.264,
    /// Rec.709, as the screen recorder of macOS writes it.
    public static func writeScreen(to url: URL, frames: Int, width: Int = 3440, height: Int = 1440,
                                   fps: Int = 60, loudness: Double = 0.25) async throws {
        try await write(to: url, codec: .h264, frames: frames, width: width, height: height, fps: fps,
                        loudness: loudness, still: screen(width: width, height: height))
    }

    /// What a camera clip of the smoke run looks like at its full size: one colour, patches,
    /// the frame's number and a tone. ProRes, Rec.709.
    public static func writeCamera(to url: URL, frames: Int, width: Int = 4096, height: Int = 2160,
                                   fps: Int = 25, loudness: Double = 0.5) async throws {
        try await write(to: url, codec: .proRes422, frames: frames, width: width, height: height, fps: fps,
                        loudness: loudness, still: camera(width: width, height: height))
    }

    /// A clip of one still picture with the frame's number in it, written fast enough for
    /// full sizes.
    private static func write(to url: URL, codec: AVVideoCodecType, frames: Int, width: Int, height: Int,
                              fps: Int, loudness: Double, still picture: Data) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String: Any] = [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if codec == .h264 {
            settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: width * height * 4]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        let sound = try soundInput(channels: 1)
        writer.add(sound.0)
        guard writer.startWriting() else { throw writer.error ?? Failed(what: "cannot write \(url.path)") }
        writer.startSession(atSourceTime: .zero)
        let samples = try tone([loudness], track: nil, count: frames * 48000 / fps, format: sound.1)
        guard sound.0.append(samples) else { throw writer.error ?? Failed(what: "cannot append sound") }
        sound.0.markAsFinished()
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
            guard let buffer = made else { throw Failed(what: "no pixel buffer") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            picture.withUnsafeBytes { still in
                for y in 0..<height { memcpy(base + y * row, still.baseAddress! + y * width * 4, width * 4) }
            }
            for (bit, cell) in numberCells(width: width, height: height).enumerated() {
                let level: Int32 = frame >> bit & 1 == 1 ? 235 : 20
                for y in cell.y { memset(base + y * row + cell.x.lowerBound * 4, level, cell.x.count * 4) }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps))) else {
                throw writer.error ?? Failed(what: "cannot append frame \(frame)")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: Int32(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failed(what: "writing \(url.path) failed") }
    }

    private static func camera(width: Int, height: Int) -> Data {
        // Blue, green, red, alpha.
        var line: [UInt8] = []
        for x in 0..<width {
            line += x < width / 16 || x >= width - width / 16 ? [40, 220, 220, 255] : [130, 90, 60, 255]
        }
        var data = Data(capacity: width * height * 4)
        for _ in 0..<height { data.append(contentsOf: line) }
        return data
    }

    /// The still part of a screen's picture, as BGRA bytes without padding.
    private static func screen(width: Int, height: Int) throws -> Data {
        var data = Data(count: width * height * 4)
        try data.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.itur_709)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw Failed(what: "no drawing context") }
            func colour(_ c: SIMD3<Int>) -> CGColor {
                CGColor(colorSpace: context.colorSpace!,
                        components: [CGFloat(c.x) / 255, CGFloat(c.y) / 255, CGFloat(c.z) / 255, 1])!
            }
            /// `y` counts from the top.
            func fill(_ c: SIMD3<Int>, _ rect: CGRect) {
                context.setFillColor(colour(c))
                context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
            }
            func write(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, _ c: SIMD3<Int>) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, size, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour(c),
                ]))
                context.textPosition = CGPoint(x: x, y: CGFloat(height) - y)
                CTLineDraw(line, context)
            }
            let w = CGFloat(width), h = CGFloat(height)
            fill(SIMD3(244, 244, 246), CGRect(x: 0, y: 0, width: w, height: h))
            // A title bar and a dark frame round the whole screen, so that a cut shows.
            fill(SIMD3(52, 56, 66), CGRect(x: 0, y: 0, width: w, height: h * 0.06))
            fill(SIMD3(220, 120, 30), CGRect(x: 0, y: 0, width: w * 0.012, height: h))
            fill(SIMD3(220, 120, 30), CGRect(x: w * 0.988, y: 0, width: w * 0.012, height: h))
            write("Generated screen recording \(width) x \(height) - the quick brown fox jumps over the lazy dog",
                  x: w * 0.02, y: h * 0.043, size: max(8, h * 0.022), SIMD3(255, 255, 255))
            var y = h * 0.10
            for (index, size) in [14, 16, 18, 22, 14, 16, 18, 22].enumerated() {
                let points = CGFloat(size) * h / 1440
                write("\(size) px  line \(index + 1): func frames(at rate: FrameRate) -> Int { count * rate.frames / rate.seconds }  0123456789",
                      x: w * 0.27, y: y, size: points, SIMD3(24, 24, 28))
                y += h * 0.05
            }
            for (index, patch) in patches.enumerated() {
                let place = patchPlaces(index)
                fill(patch, CGRect(x: place.minX * w, y: place.minY * h, width: place.width * w, height: place.height * h))
            }
        }
        return data
    }
}
