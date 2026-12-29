import AVFoundation

/// A folder under the system's temporary directory, removed when released.
public final class TemporaryFolder: Sendable {
    public let url: URL

    public init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("video-edit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// Generated clips whose frames carry a known colour, so a frame number can be read back.
public enum TestClips {
    /// RGB of a frame: the red level names the frame, repeating every 50 frames.
    public static func colour(_ frame: Int) -> SIMD3<Int> { SIMD3(30 + 4 * (frame % 50), 64, 128) }

    struct Failed: Error { let what: String }

    /// ProRes 422 in a .mov, H.264 in a .mp4, Rec.709 tags, no sound.
    /// With `moving`, a white bar also moves across, so that no two frames look alike.
    public static func write(to url: URL, frames: Int, width: Int, height: Int, fps: Int, moving: Bool = false) async throws {
        try? FileManager.default.removeItem(at: url)
        let mp4 = url.pathExtension.lowercased() == "mp4"
        let writer = try AVAssetWriter(outputURL: url, fileType: mp4 ? .mp4 : .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: mp4 ? AVVideoCodecType.h264 : AVVideoCodecType.proRes422,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failed(what: "cannot write \(url.path)") }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
            guard let buffer = made else { throw Failed(what: "no pixel buffer") }
            let rgb = colour(frame)
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let p = base + y * row + x * 4
                    p[0] = UInt8(rgb.z); p[1] = UInt8(rgb.y); p[2] = UInt8(rgb.x); p[3] = 255
                }
            }
            if moving {
                let left = frame * 16 % (width - 32)
                for y in 0..<height { memset(base + y * row + left * 4, 255, 32 * 4) }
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
}
