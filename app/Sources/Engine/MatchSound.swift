import AVFoundation
import Accelerate

/// The first `seconds` of the sound of a file, from `start`, as one channel at `matchRate`:
/// the channels are averaged. Works for camera clips and WAV recordings alike. Only reads.
func monoSound(of url: URL, from start: Double = 0, seconds: Double = 60) async throws -> [Float] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
        throw Failure("\(url.lastPathComponent) has no sound.")
    }
    let whole = try await track.load(.timeRange)
    let range = CMTimeRange(start: whole.start + CMTime(seconds: start, preferredTimescale: 96000),
                            duration: CMTime(seconds: seconds, preferredTimescale: 96000))
    // Reading blocks its thread. On the threads of Swift's tasks that can stop every task,
    // as an export once did (Export.swift), so it has a thread of its own.
    nonisolated(unsafe) let sound = track  // only read, and only on the queue
    return try await withCheckedThrowingContinuation { done in
        readingQueue.async { done.resume(with: Result { try mono(of: asset, sound, range) }) }
    }
}

private let readingQueue = DispatchQueue(label: "sound matching", qos: .userInitiated)

private func mono(of asset: AVAsset, _ track: AVAssetTrack, _ range: CMTimeRange) throws -> [Float] {
    let reader = try AVAssetReader(asset: asset)
    reader.timeRange = range
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Int(matchRate),
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
    ])
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Failure("The sound cannot be read.") }
    var mono: [Float] = []
    while let buffer = output.copyNextSampleBuffer() {
        guard buffer.numSamples > 0, let block = buffer.dataBuffer,
              let channels = buffer.formatDescription?.audioStreamBasicDescription.map({ Int($0.mChannelsPerFrame) }),
              channels > 0 else { continue }
        var values = [Float](repeating: 0, count: block.dataLength / 4)
        try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
        let frames = values.count / channels
        var sum = [Float](repeating: 0, count: frames)
        values.withUnsafeBufferPointer { samples in
            sum.withUnsafeMutableBufferPointer { sum in
                for channel in 0..<channels {
                    vDSP_vadd(samples.baseAddress! + channel, channels, sum.baseAddress!, 1, sum.baseAddress!, 1,
                              vDSP_Length(frames))
                }
            }
        }
        mono += vDSP.divide(sum, Float(channels))
    }
    if reader.status == .failed { throw reader.error ?? Failure("The sound cannot be read.") }
    return mono
}
