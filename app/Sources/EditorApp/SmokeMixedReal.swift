import AVFoundation
import AppKit
import Engine
import VideoToolbox

/// check-real.sh mixed: a film of real camera clips (.braw), real clips of other rates (a
/// phone's, a 25 fps export) and a generated screen recording. It says what each clip was
/// read as, exports a few seconds and compares every film frame with the source picture of
/// its time, then plays half a minute of cuts and counts the frames. The clips are only
/// read, and no picture of them is stored.
extension Smoke.Run {
    mutating func mixedReal(braw: URL, other: URL, screen: URL, out: URL) async throws {
        var camera: [Clip] = []
        for url in try clipFiles(in: braw) where url.pathExtension.lowercased() == "braw" && camera.count < 2 {
            let clip = try await openClip(url)
            if clip.seconds >= 8, camera.first.map({ $0.rate == clip.rate }) ?? true { camera.append(clip) }
        }
        guard camera.count == 2 else { throw Failure("the folder has no two .braw clips of one rate") }
        var others: [Clip] = []
        for url in try clipFiles(in: other) where url.pathExtension.lowercased() != "braw" {
            let started = ContinuousClock.now
            let clip = try await openClip(url)
            let taken = ContinuousClock.now - started
            print("smoke:        \(clip.name) \(clip.width)x\(clip.height): \(framesPerSecond(clip.rate)) "
                + "(\(clip.rate.frames)/\(clip.rate.seconds)), \(clip.frameCount) frames, "
                + "variable \(clip.variable), opened in \(taken)")
            others.append(clip)
        }
        let recording = try await openClip(screen.appendingPathComponent("screen.mov"))
        let rate = camera[0].rate
        let second = Int(rate.perSecond.rounded())

        // Every other clip, from two thirds into it, between the two camera clips.
        var film = Film(rate: rate)
        func add(_ clip: Clip, seconds: Double) throws {
            let count = Int(seconds * Double(second))
            let start = max(min(clip.frames(at: rate) * 2 / 3, clip.frames(at: rate) - count), 0)
            try film.apply(.append(clip, start: start, count: min(count, clip.frames(at: rate))))
        }
        try add(camera[0], seconds: 2)
        for clip in others { try add(clip, seconds: 1.5) }
        try add(recording, seconds: 1.5)
        try add(camera[1], seconds: 2)
        // With no look, every frame against its source picture. Then with the look, the middle
        // of each piece as check-real.sh export does it: the camera pieces graded on the processor.
        var plain = film
        for clip in plain.clips { try plain.apply(.colour(.clip(clip.url, .asRecorded))) }
        if let made = try await exported(plain, to: out) {
            try await compare(plain, with: made.file)
            try FileManager.default.removeItem(at: made.file)
        }
        var looked = film
        try model.useCheckLook(&looked)
        if let made = try await exported(looked, to: out) {
            try await checkExport(made.file, film: looked, seconds: made.seconds, bytes: made.bytes)
            try FileManager.default.removeItem(at: made.file)
        }

        // Half a minute of cuts for the playback measurement.
        var played = Film(rate: rate)
        var used: [URL: Int] = [:]
        let phones = others.filter { abs($0.rate.perSecond - 30) < 0.1 }
        for clip in [camera[0], recording, phones.first ?? others[0], camera[1],
                     phones.last ?? others[0], recording] {
            let start = used[clip.url, default: 0]
            let count = min(5 * second, clip.frames(at: rate) - start)
            try played.apply(.append(clip, start: start, count: count))
            used[clip.url] = start + count
        }
        try model.useCheckLook(&played)
        let cuts = played.placements.dropFirst().map(\.start)
        var lines: [String] = []
        for pass in 1...2 {
            lines.append(try await measure("plain cuts, pass \(pass)", "mixed", film: played, cuts: cuts, scaled: true))
        }
        lines.append(try await jumps("mixed", film: played))
        print("| what | clips | start-up | frames due | dropped | late | at start / cuts / elsewhere | worst delay "
            + "| pictures on screen | longest on screen | held too long | load average |")
        lines.forEach { print($0) }
    }

    private mutating func exported(_ film: Film, to out: URL) async throws
        -> (file: URL, seconds: Double, bytes: Int)?
    {
        model.useForCheck(film)
        let export = ExportModel(model: model)
        model.exporting = export
        export.folder = out
        export.name = "mixed"
        check(export.refused == nil, "export: \(export.refused ?? "the target is accepted")")
        export.start()
        try await wait("the export", seconds: 600) { !export.running }
        model.exporting = nil
        guard case .done(let file, let seconds, let bytes) = export.state else {
            check(false, "export: \(export.state)")
            return nil
        }
        return (file, seconds, bytes)
    }

    private mutating func compare(_ film: Film, with file: URL) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var written: [[UInt8]] = []
        try await pictures(of: asset, from: 0, to: .infinity) { image, _ in
            written.append(points(image, placed: CGRect(x: 0, y: 0, width: film.size.width, height: film.size.height),
                                  in: CGSize(width: film.size.width, height: film.size.height)))
        }
        check(written.count == film.frameCount, "export: \(written.count) of \(film.frameCount) frames")
        for placed in film.placements {
            try await compare(placed.segment, at: placed.start, of: film, written: written, file: asset)
        }
    }

    /// Each film frame of the segment against the source picture that is on screen at its
    /// time and against the two before and after it, and the sound against the source's.
    private mutating func compare(_ segment: Segment, at: Int, of film: Film, written: [[UInt8]],
                                  file: AVURLAsset) async throws {
        let clip = segment.clip
        let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return }
        let begin = try await video.load(.timeRange).start.seconds
        let from = film.rate.time(ofFrame: segment.start).seconds
        let length = film.rate.time(ofFrame: segment.count).seconds
        let frame = CGSize(width: film.size.width, height: film.size.height)
        let scale = framingScale(width: clip.width, height: clip.height, in: film.size, segment.framing)
        let placed = CGSize(width: CGFloat(clip.width) * scale, height: CGFloat(clip.height) * scale)
        let place = CGRect(x: (frame.width - placed.width) / 2, y: (frame.height - placed.height) / 2,
                           width: placed.width, height: placed.height)
        var times: [Double] = [], source: [[Double]] = []
        try await pictures(of: asset, from: begin + max(from - 0.3, 0), to: begin + from + length + 0.2) { image, time in
            times.append(time - begin)
            source.append(normal(points(image, placed: place, in: frame)))
        }
        var same = 0, told = 0, toldSame = 0, worst = 0
        for f in 0..<segment.count where at + f < written.count {
            let now = film.rate.time(ofFrame: segment.start + f).seconds
            guard let due = times.lastIndex(where: { $0 <= now + 0.000_01 }) else { continue }
            let shown = normal(written[at + f])
            let near = max(due - 2, 0)...min(due + 2, source.count - 1)
            let best = near.min { distance(shown, source[$0]) < distance(shown, source[$1]) }!
            if best == due { same += 1 } else { worst = max(worst, abs(best - due)) }
            // Only where the picture differs clearly from its neighbours can it be told apart.
            let neighbours = [due - 1, due + 1].filter(source.indices.contains)
            if neighbours.allSatisfy({ distance(source[due], source[$0]) > 2 * distance(shown, source[due]) }) {
                told += 1
                if best == due { toldSame += 1 }
            }
        }
        let heard = try await mono(asset, from: from, length: length)
        let made = try await mono(file, from: film.rate.time(ofFrame: at).seconds, length: length)
        let (alike, levels) = likeness(heard, made)
        // Where else it would fit better, up to 10 ms early or late, by its first fifth of a
        // second: the whole piece at every place takes minutes in a debug build.
        var lag = 0
        if alike < 0.99 {
            let head = Array(heard.prefix(9600))
            lag = (-480...480).max { likeness(head, shifted(made, $0)).0 < likeness(head, shifted(made, $1)).0 }!
        }
        print("smoke:        \(clip.name) from film frame \(segment.start): \(same) of \(segment.count) frames "
            + "nearest the picture of their time (farthest off \(worst)), \(toldSame) of \(told) that can be told apart; "
            + "sound likeness \(String(format: "%.3f", alike)) (best \(String(format: "%.3f", likeness(heard, shifted(made, lag)).0)) "
            + "at \(lag) samples), level source \(levels.0) film \(levels.1)")
        check(toldSame == told, "\(clip.name): each frame that can be told apart is that of its time")
        check(heard.isEmpty || alike > 0.9, "\(clip.name): the sound of its time")
    }

    /// The pictures of the file between two times of its track, one after the other.
    private func pictures(of asset: AVAsset, from: Double, to: Double, _ take: (CGImage, Double) -> Void) async throws {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        if to.isFinite {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600_000),
                                           end: CMTime(seconds: to, preferredTimescale: 600_000))
        }
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = sample.imageBuffer else { continue }
            var image: CGImage?
            VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image)
            if let image { take(image, sample.presentationTimeStamp.seconds) }
        }
        if reader.status == .failed { throw reader.error ?? Failure("reading stopped") }
    }

    /// Brightness of each point, with the mean taken out and the spread made 1, so that a
    /// look does not matter.
    private func normal(_ bytes: [UInt8]) -> [Double] {
        let values = stride(from: 0, to: bytes.count, by: 4).map {
            Double(bytes[$0]) * 0.2 + Double(bytes[$0 + 1]) * 0.7 + Double(bytes[$0 + 2]) * 0.1
        }
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
        return values.map { ($0 - mean) / max(spread, 1) }
    }

    private func distance(_ a: [Double], _ b: [Double]) -> Double {
        zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.count)
    }

    /// The sound of a stretch as one channel at 48 kHz.
    private func mono(_ asset: AVAsset, from: Double, length: Double) async throws -> [Float] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let channels = Int(try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 1)
        let begin = try await asset.loadTracks(withMediaType: .video).first?.load(.timeRange).start.seconds ?? 0
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.timeRange = CMTimeRange(start: CMTime(seconds: begin + from, preferredTimescale: 48000),
                                       duration: CMTime(seconds: length, preferredTimescale: 48000))
        reader.add(output)
        reader.startReading()
        var all: [Float] = []
        while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
            var values = [Float](repeating: 0, count: block.dataLength / 4)
            _ = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for start in stride(from: 0, to: values.count - channels + 1, by: channels) {
                all.append(values[start..<start + channels].reduce(0, +) / Float(channels))
            }
        }
        return all
    }

    private func shifted(_ sound: [Float], _ lag: Int) -> [Float] {
        lag >= 0 ? Array(sound.dropFirst(lag).prefix(96000)) : [Float](repeating: 0, count: -lag) + sound.prefix(96000)
    }

    /// How alike two sounds are at the same place, 1 for the same, and their levels.
    private func likeness(_ a: [Float], _ b: [Float]) -> (Double, (String, String)) {
        var ab = 0.0, aa = 0.0, bb = 0.0
        for (x, y) in zip(a, b) {
            ab += Double(x * y)
            aa += Double(x * x)
            bb += Double(y * y)
        }
        let n = Double(max(min(a.count, b.count), 1))
        return (aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0,
                (String(format: "%.4f", (aa / n).squareRoot()), String(format: "%.4f", (bb / n).squareRoot())))
    }
}
