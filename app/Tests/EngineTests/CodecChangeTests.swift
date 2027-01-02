import AVFoundation
import Testing
import TestClips
@testable import Engine

private let camera = blackmagicBenchmark
/// The generated pictures: small and short, to spare the disk.
private let small = FrameSize(width: 180, height: 320), frames = 100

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

/// Plays the film until frame `to` and gives the frames that arrived.
@MainActor private func played(_ composed: FilmComposition, rate: FrameRate, to: Int) async throws -> Set<Int> {
    let item = composed.playerItem()
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.actionAtItemEnd = .pause
    let meter = FrameMeter(item: item, rate: rate)
    meter.start()
    player.play()
    let end = ContinuousClock.now + .seconds(40)
    while player.currentTime().seconds < rate.time(ofFrame: to).seconds, ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(200))
    player.pause()
    return Set(await meter.stop().arrivals.map(\.frame))
}

/// Whether a clip's picture at a frame needs the ones before it.
private func isBetweenKeyFrames(_ clip: Clip, _ frame: Int) async throws -> Bool {
    let track = try #require(try await AVURLAsset(url: clip.url).loadTracks(withMediaType: .video).first)
    let cursor = try #require(track.makeSampleCursor(presentationTimeStamp: clip.rate.time(ofFrame: frame)))
    return !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue
}

extension OneAtATime {
/// A film whose pictures come in several codecs (ticket 0031). On one video track with
/// Blackmagic RAW, an H.264 piece that began between two key frames, after a camera clip,
/// stood still in the viewer and was exported as the camera's last picture. Camera clips have
/// a track of their own; all others share one.
@MainActor struct CodecChangeTests {
    init() { registerProfessionalFormats() }

    /// H.264 from its start, a camera clip, then H.264 from between two key frames. With the
    /// camera clip as log the film goes through the compositor, else through the system's.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: camera.path)), arguments: [false, true])
    func anH264PieceFromBetweenItsKeyFramesPlaysAndExportsAfterACameraClip(graded: Bool) async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let url = folder.url.appendingPathComponent("phone.mp4")
        try await TestClips.write(to: url, frames: frames, width: small.width, height: small.height, fps: 25,
                                  moving: true, numbered: true)
        let phone = try await openClip(url), other = try await openClip(camera)
        // The third piece must not begin on a key frame, or the test shows nothing.
        #expect(try await isBetweenKeyFrames(phone, 37))
        var film = Film(rate: phone.rate, size: small)
        try film.apply(.append(phone, start: 0, count: 25))
        try film.apply(.append(other, start: 0, count: 1))
        try film.apply(.append(phone, start: 37, count: 40))
        var looks = LookFiles.installed
        if graded {
            let cube = try cubeFile(in: folder, "look.cube") { $0 }
            looks = LookFiles(gen5: cube, arriRec709: cube)
            try film.apply(.colour(.clip(other.url, .log)))
        } else {
            try film.apply(.colour(.clip(other.url, .asRecorded)))
        }
        let composed = try await composition(for: film, looks: looks)

        let arrived = try await played(composed, rate: film.rate, to: 64).filter { (26..<66).contains($0) }

        // Half of the third piece is far more than a busy Mac loses, and it had none.
        #expect(arrived.count > 20, "\(arrived.count) of 40 pictures after the camera clip")
        let target = out.url.appendingPathComponent("film.mp4")
        try await export(film, to: target, looks: looks)
        let written = try await numbers(inFile: target)
        let wrong = (0..<40).filter { written[26 + $0] != 37 + $0 }
        #expect(wrong.isEmpty, "\(wrong.count) wrong pictures, the first at film frame \(26 + (wrong.first ?? 0))")
        #expect((0..<25).allSatisfy { written[$0] == $0 })
    }

    /// What shares the other track: H.264 and HEVC in turn, each way from between two key
    /// frames, with a ProRes piece among them.
    @Test(arguments: [false, true])
    func h264HevcAndProResPiecesFromBetweenKeyFramesPlayAndExportOnTheirOneTrack(graded: Bool) async throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        var clips: [Clip] = []
        for (name, codec) in [("h264.mp4", AVVideoCodecType.h264), ("hevc.mov", .hevc), ("prores.mov", .proRes422)] {
            let url = folder.url.appendingPathComponent(name)
            try await TestClips.write(to: url, frames: frames, width: small.width, height: small.height, fps: 25,
                                      moving: true, numbered: true, codec: codec)
            clips.append(try await openClip(url))
        }
        let (h264, hevc, prores) = (clips[0], clips[1], clips[2])
        let pieces: [(clip: Clip, start: Int)] =
            [(h264, 0), (hevc, 37), (h264, 67), (prores, 10), (hevc, 73), (h264, 47)]
        // Every piece of H.264 and HEVC after the first begins between two key frames.
        for piece in pieces.dropFirst() where piece.clip != prores {
            #expect(try await isBetweenKeyFrames(piece.clip, piece.start), "\(piece.clip.name) \(piece.start)")
        }
        let length = 25
        var film = Film(rate: h264.rate, size: small)
        for piece in pieces { try film.apply(.append(piece.clip, start: piece.start, count: length)) }
        var looks = LookFiles.installed
        if graded {
            let cube = try cubeFile(in: folder, "look.cube") { $0 }
            looks = LookFiles(gen5: cube, arriRec709: cube)
            try film.apply(.colour(.clip(prores.url, .log)))
        }
        let composed = try await composition(for: film, looks: looks)
        #expect(composed.composition.tracks(withMediaType: .video).count == 1)

        let arrived = try await played(composed, rate: film.rate, to: film.frameCount - 2)

        for index in pieces.indices {
            let shown = arrived.filter { (index * length..<(index + 1) * length).contains($0) }.count
            #expect(shown > length / 2, "piece \(index): \(shown) of \(length) pictures")
        }
        let target = out.url.appendingPathComponent("film.mp4")
        try await export(film, to: target, looks: looks)
        let written = try await numbers(inFile: target)
        let due = pieces.flatMap { piece in (0..<length).map { piece.start + $0 } }
        let wrong = due.indices.filter { written[$0] != due[$0] }
        #expect(wrong.isEmpty, "\(wrong.count) wrong pictures, the first at film frame \(wrong.first ?? 0)")
    }
}
}
