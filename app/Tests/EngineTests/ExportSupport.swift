import AVFoundation
import CryptoKit
import TestClips
@testable import Engine

/// What an exported file holds, read back from the file itself.
struct Written {
    let frames: Int
    let width: Int
    let height: Int
    let codec: String
    let seconds: Double

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure("\(url.lastPathComponent) has no video")
        }
        let (size, formats, range) = try await track.load(.naturalSize, .formatDescriptions, .timeRange)
        width = Int(size.width)
        height = Int(size.height)
        let type = formats[0].mediaSubType.rawValue
        codec = String((0..<4).map { Character(UnicodeScalar(UInt8(type >> (24 - 8 * $0) & 0xff))) })
        seconds = range.duration.seconds
        // Decoded pictures, not packets: a frame that cannot be shown does not count.
        nonisolated(unsafe) let pictures = track  // only read, and only on the thread below
        frames = try await onOwnThread {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: pictures, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
            reader.add(output)
            reader.startReading()
            var count = 0
            while let sample = output.copyNextSampleBuffer() {
                if sample.imageBuffer != nil { count += 1 }
            }
            return count
        }
    }
}

/// Runs `work` on a thread of its own. Reading a file with `copyNextSampleBuffer` blocks its
/// thread; on the threads of Swift's tasks that can stop every test.
func onOwnThread<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { done in
        Thread.detachNewThread { done.resume(with: Result { try work() }) }
    }
}

/// A generated clip in `folder`, opened.
func generated(_ folder: TemporaryFolder, _ name: String, width: Int = 512, height: Int = 270,
               frames: Int = 24, fps: Int = 24, edges: Bool = false, sound: [Double] = []) async throws -> Clip {
    let url = folder.url.appendingPathComponent(name)
    try await TestClips.write(to: url, frames: frames, width: width, height: height, fps: fps, edges: edges,
                              sound: sound)
    return try await openClip(url)
}

/// The sound of a file: its codec, and the loudness (RMS, 0 to 1) of each channel between
/// two times.
struct Heard {
    let codec: AudioFormatID
    let channels: Int
    let seconds: Double
    private let samples: [Float]

    init?(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let (formats, range) = try await track.load(.formatDescriptions, .timeRange)
        let stream = formats[0].audioStreamBasicDescription!
        codec = stream.mFormatID
        channels = Int(stream.mChannelsPerFrame)
        seconds = range.duration.seconds
        nonisolated(unsafe) let sound = track  // only read, and only on the thread below
        samples = try await onOwnThread {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: sound, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ])
            reader.add(output)
            reader.startReading()
            var all: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = buffer.dataBuffer else { continue }
                var values = [Float](repeating: 0, count: block.dataLength / 4)
                try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
                all += values
            }
            return all
        }
    }

    func loudness(channel: Int, from: Double, to: Double) -> Double {
        let first = Int(from * 48000), last = min(Int(to * 48000), samples.count / channels)
        guard last > first else { return 0 }
        let sum = (first..<last).reduce(0.0) { $0 + Double(samples[$1 * channels + channel]) * Double(samples[$1 * channels + channel]) }
        return (sum / Double(last - first)).squareRoot()
    }
}

let blackmagicBenchmark = URL(fileURLWithPath:
    "/Applications/Blackmagic RAW/Blackmagic RAW Speed Test.app/Contents/Resources/profile.braw")
let blackmagicSample = URL(fileURLWithPath: "/Applications/Blackmagic RAW/Blackmagic RAW SDK/Media/sample.braw")

/// Every file and folder below `root`, with what a write would change.
func tree(_ root: URL) throws -> [String] {
    let files = FileManager.default
    return try files.subpathsOfDirectory(atPath: root.path).sorted().map { name in
        let path = root.appendingPathComponent(name).path
        let attributes = try files.attributesOfItem(atPath: path)
        let changed = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let digest = (try? Data(contentsOf: URL(fileURLWithPath: path)))
            .map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "-"
        return "\(name) \(attributes[.size] ?? 0) \(changed) \(digest)"
    }
}
