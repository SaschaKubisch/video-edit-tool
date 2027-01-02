import AVFoundation
import Testing
import TestClips
@testable import Engine

private let camera = blackmagicBenchmark

/// The number each picture of a file carries, by its frame.
private func numbers(inFile url: URL) async throws -> [Int: Int] {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    nonisolated(unsafe) let pictures = track  // only read, and only on the thread below
    return try await onOwnThread {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: pictures, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        reader.startReading()
        var found: [Int: Int] = [:]
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let cells = TestClips.numberCells(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
            let frame = Int((sample.presentationTimeStamp.seconds * 25).rounded())
            found[frame] = cells.enumerated().reduce(0) { sum, cell in
                let x = (cell.element.x.lowerBound + cell.element.x.upperBound) / 2
                let y = (cell.element.y.lowerBound + cell.element.y.upperBound) / 2
                return sum | (bytes[y * row + x * 4 + 1] > 127 ? 1 << cell.offset : 0)
            }
        }
        return found
    }
}

extension OneAtATime {
/// A film whose pictures come in two codecs (ticket 0031). On one video track, an H.264 piece
/// that began between two key frames, after a Blackmagic RAW clip, stood still in the viewer
/// and was exported as the camera's last picture.
@MainActor struct CodecChangeTests {
    init() { registerProfessionalFormats() }

    /// H.264 from its start, a camera clip, then H.264 from between two key frames. With the
    /// camera clip as log the film goes through the compositor, else through the system's.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: camera.path)), arguments: [false, true])
    func anH264PieceFromBetweenItsKeyFramesPlaysAndExportsAfterACameraClip(graded: Bool) async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("phone.mp4")
        try await TestClips.write(to: url, frames: 200, width: 360, height: 640, fps: 25, moving: true,
                                  numbered: true)
        let phone = try await openClip(url), other = try await openClip(camera)
        // The third piece must not begin on a key frame, or the test shows nothing.
        let picture = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
        let cursor = try #require(picture.makeSampleCursor(presentationTimeStamp: phone.rate.time(ofFrame: 127)))
        #expect(!cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue)
        var film = Film(rate: phone.rate, size: FrameSize(width: 360, height: 640))
        try film.apply(.append(phone, start: 0, count: 50))
        try film.apply(.append(other, start: 0, count: 1))
        try film.apply(.append(phone, start: 127, count: 60))
        var looks = LookFiles.installed
        if graded {
            let cube = try cubeFile(in: folder, "look.cube") { $0 }
            looks = LookFiles(gen5: cube, arriRec709: cube)
            try film.apply(.colour(.clip(other.url, .log)))
        } else {
            try film.apply(.colour(.clip(other.url, .asRecorded)))
        }
        let composed = try await composition(for: film, looks: looks)

        let item = composed.playerItem()
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .pause
        let meter = FrameMeter(item: item, rate: film.rate)
        meter.start()
        player.play()
        let end = ContinuousClock.now + .seconds(20)
        while player.currentTime().seconds < film.rate.time(ofFrame: 110).seconds, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(200))
        player.pause()
        let seen = await meter.stop().arrivals
        // Half of the third piece is far more than a busy Mac loses, and it had none.
        let arrived = Set(seen.map(\.frame).filter { (51..<111).contains($0) })
        #expect(arrived.count > 30, "\(arrived.count) of 60 pictures after the camera clip")

        let target = out.url.appendingPathComponent("film.mp4")
        try await export(film, to: target, looks: looks)
        let written = try await numbers(inFile: target)
        let wrong = (0..<60).filter { written[51 + $0] != 127 + $0 }
        #expect(wrong.isEmpty, "\(wrong.count) wrong pictures, the first at film frame \(51 + (wrong.first ?? 0))")
        #expect((0..<50).allSatisfy { written[$0] == $0 })
    }
}
}
