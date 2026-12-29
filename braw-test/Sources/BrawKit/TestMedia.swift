import AVFoundation

/// Generated clips whose frames carry known colours, so a frame number can be read back.
public enum TestMedia {
    /// Clip A counts in red, clip B in blue: 40 + 4 * frame.
    public static func colourA(_ frame: Int) -> SIMD3<Int> { SIMD3(40 + 4 * frame, 64, 32) }
    public static func colourB(_ frame: Int) -> SIMD3<Int> { SIMD3(32, 96, 40 + 4 * frame) }

    /// ProRes 422 .mov, Rec.709 tags, with mono 48 kHz PCM sound (a short beep at the start) if `audio`.
    public static func writeClip(
        to url: URL, frames: Int = 48, width: Int = 320, height: Int = 180, fps: Int = 24,
        audio: Bool = true, colour: (Int) -> SIMD3<Int>
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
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
        // Sound is muxed in afterwards from a WAV, which keeps this writer simple.
        guard writer.startWriting() else { throw writer.error ?? Failure("cannot write \(url.path)") }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let buffer else { throw Failure("no pixel buffer") }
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
            CVPixelBufferUnlockBaseAddress(buffer, [])
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(frame), timescale: Int32(fps))) else {
                throw writer.error ?? Failure("cannot append frame \(frame)")
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: Int32(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure("writing \(url.path) failed") }
        if audio { try await addSound(to: url, seconds: Double(frames) / Double(fps)) }
    }

    private static func addSound(to url: URL, seconds: Double) async throws {
        let folder = url.deletingLastPathComponent()
        let wav = folder.appendingPathComponent(UUID().uuidString + ".wav")
        let merged = folder.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: wav) }
        try writeWAV(to: wav, seconds: seconds, burstAt: 0)
        let composition = AVMutableComposition()
        for (source, type) in [(url, AVMediaType.video), (wav, .audio)] {
            let asset = AVURLAsset(url: source)
            guard let track = try await asset.loadTracks(withMediaType: type).first,
                  let target = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure("cannot add sound") }
            try target.insertTimeRange(try await track.load(.timeRange), of: track, at: .zero)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure("cannot add sound")
        }
        try await session.export(to: merged, as: .mov)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: merged)
    }

    /// 16 bit mono 48 kHz. Silence with one 0.1 s tone burst starting at `burstAt`.
    public static func writeWAV(to url: URL, seconds: Double, burstAt: Double) throws {
        let rate = 48000
        let count = Int(seconds * Double(rate))
        let burst = Int(burstAt * Double(rate))..<Int((burstAt + 0.1) * Double(rate))
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: "RIFF".utf8); put(UInt32(36 + count * 2)); data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(UInt32(count * 2))
        for i in 0..<count {
            put(burst.contains(i) ? Int16(12000 * sin(Double(i) * 2 * .pi * 1000 / Double(rate))) : Int16(0))
        }
        try data.write(to: url)
    }
}

/// Time of the first audible sample of the file's first audio track, or nil if silent.
public func firstSoundTime(_ url: URL) async throws -> Double? {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        AVNumberOfChannelsKey: 1, AVSampleRateKey: 48000,
    ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure("cannot read audio") }
    defer { reader.cancelReading() }
    while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var values = [Int16](repeating: 0, count: CMBlockBufferGetDataLength(block) / 2)
        let status = values.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
        }
        guard status == noErr else { throw Failure("cannot copy audio: \(status)") }
        if let i = values.firstIndex(where: { abs(Int($0)) > 2000 }) {
            return CMSampleBufferGetPresentationTimeStamp(sample).seconds + Double(i) / 48000
        }
    }
    return nil
}
