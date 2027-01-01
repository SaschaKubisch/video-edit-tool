import AVFoundation
import AppKit
import Engine

/// The export part of the smoke run.
extension Smoke.Run {
    /// The states of the export sheet, after the timeline part: the film is the one that
    /// part built with the app's add action. `out` is a temporary folder.
    mutating func exportStates(clips: URL, out: URL) async throws {
        guard let film = model.film, !film.segments.isEmpty else {
            return check(false, "export: the timeline has a film")
        }
        model.selection = model.entries.first { $0.name == "a.mov" }?.url
        try await wait("a.mov in the viewer") { model.viewer.state == .ready }
        try await shot("walkthrough-19-export-button")

        let export = ExportModel(model: model)
        model.exporting = export
        try await wait("the export sheet") { window?.attachedSheet != nil }
        export.name = "farm day"
        export.folder = clips
        check(export.refused != nil, "export: a folder with originals is refused (\(export.refused ?? "no reason"))")
        try await shot("walkthrough-20-export-refused")

        export.folder = out
        export.changed()
        check(export.refused == nil && export.size == .new, "export: ready, 3840 x 2160")
        try await shot("walkthrough-21-export-ready")

        // The timeline's add key is E. Typed into the sheet, it must not reach the timeline.
        if let sheet = window?.attachedSheet {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let key = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: sheet.windowNumber, context: nil, characters: "e",
                                              charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14) {
                    NSApp.sendEvent(key)
                }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        check(model.film == film, "export: E typed in the sheet adds no clip")
        export.name = "farm day"

        // Hold the export half way, so that its progress can be looked at and cancelled.
        let hold = DispatchSemaphore(value: 0)
        export.atProgress = { if $0 == 0.5 { hold.wait() } }
        export.start()
        try await wait("half of the export", seconds: 60) {
            if case .running(let fraction) = export.state { fraction == 0.5 } else { false }
        }
        try await shot("walkthrough-22-exporting")
        export.cancel()
        hold.signal()
        try await wait("the cancel") { !export.running }
        let left = try FileManager.default.contentsOfDirectory(atPath: out.path)
        check(export.state == .stopped && left.isEmpty, "export: cancelled, nothing left (\(export.state), \(left))")
        try await shot("walkthrough-23-export-cancelled")

        export.atProgress = nil
        export.start()
        try await wait("the export", seconds: 60) { !export.running }
        if case .done(let file, _, let bytes) = export.state {
            check(file.lastPathComponent == "farm day.mp4" && bytes > 0, "export: done, \(bytes) bytes")
            let frames = try await decodedFrames(AVURLAsset(url: file))
            check(frames == film.frameCount, "export: \(frames) frames, the timeline's film has \(film.frameCount)")
        } else {
            check(false, "export: done (\(export.state))")
        }
        try await shot("walkthrough-24-export-done")

        export.changed()
        export.size = FrameSize(width: 4096, height: 2160)
        check(export.replaces && model.film?.size.width == 4096, "export: the file exists, Replace is offered")
        try await shot("walkthrough-25-export-replace")
        model.exporting = nil
    }

    /// Real clips: a film of one second of each of up to four clips of one frame rate, both
    /// camera shapes among them when the folder has them, exported through the sheet's
    /// model to `out`. No screenshots and no files are kept: the pictures are private.
    mutating func exportReal(folder: URL, limit: Int?, out: URL) async throws {
        model.limit = limit
        model.open(folder)
        try await wait("the folder", seconds: 240) {
            if case .failed = model.folder { true } else if case .read = model.folder { true } else { false }
        }
        let braw = model.entries.compactMap(\.clip).filter { $0.url.pathExtension.lowercased() == "braw" }
        guard let rate = braw.first?.rate else { return check(false, "export: the folder has .braw clips") }
        let same = braw.filter { $0.rate == rate && $0.frameCount >= Int(rate.perSecond.rounded()) }
        var chosen: [Clip] = []
        for clip in same where !chosen.contains(where: { $0.height == clip.height }) { chosen.append(clip) }
        for clip in same where chosen.count < 4 && !chosen.contains(clip) { chosen.append(clip) }
        check(!chosen.isEmpty, "export: \(chosen.count) clips at \(framesPerSecond(rate))")

        var film = Film(rate: rate)
        let second = Int(rate.perSecond.rounded())
        for clip in chosen {
            let start = (clip.frameCount - second) / 2
            try film.apply(.append(clip, start: start, count: second))
            print("smoke:        \(clip.name) \(clip.width)x\(clip.height), frames \(start) to \(start + second)")
        }
        try model.useCheckLook(&film)
        model.useForCheck(film)
        for size in [FrameSize(width: 3840, height: 2160), FrameSize(width: 4096, height: 2160)] {
            let export = ExportModel(model: model)
            model.exporting = export
            export.size = size
            export.folder = out
            export.name = "real \(size.width)"
            check(export.refused == nil, "export: \(export.refused ?? "the target is accepted")")
            export.start()
            try await wait("the export", seconds: 240) { !export.running }
            guard case .done(let file, let seconds, let bytes) = export.state else {
                check(false, "export at \(size.width)x\(size.height): \(export.state)")
                continue
            }
            try await checkExport(file, film: model.film!, seconds: seconds, bytes: bytes)
            model.exporting = nil
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Reads the file back: size, every frame, sound, data rate, and the picture of the
    /// middle of each piece against the camera frame, cut and placed by the settled rule.
    private mutating func checkExport(_ file: URL, film: Film, seconds: Double, bytes: Int) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            return check(false, "export: the file has video")
        }
        let (size, range, rate, formats) = try await video.load(
            .naturalSize, .timeRange, .estimatedDataRate, .formatDescriptions)
        let frames = try await decodedFrames(asset)
        let sound = try await asset.loadTracks(withMediaType: .audio).first
        var channels = 0
        if let sound { channels = Int(try await sound.load(.formatDescriptions).first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 0) }
        let length = Double(film.frameCount) / film.rate.perSecond
        print(String(format: "smoke:        %dx%d, %d frames, %.2f s of film, %d bytes, picture %.1f Mbit/s, exported in %.1f s (%.1f frames per second)",
                     Int(size.width), Int(size.height), frames, range.duration.seconds, bytes, Double(rate) / 1e6,
                     seconds, Double(frames) / seconds))
        check(Int(size.width) == film.size.width && Int(size.height) == film.size.height, "export: the film's full size")
        check(frames == film.frameCount, "export: \(frames) of \(film.frameCount) frames")
        check(abs(range.duration.seconds - length) < 0.001, "export: the film's length")
        check(channels == 2, "export: sound with \(channels) channels")
        print("smoke:        colour tags of the file: \(tags(formats.first))")

        let exported = AVAssetImageGenerator(asset: asset)
        exported.requestedTimeToleranceBefore = .zero
        exported.requestedTimeToleranceAfter = .zero
        var at = 0
        for segment in film.segments {
            let source = AVAssetImageGenerator(asset: AVURLAsset(url: segment.clip.url))
            source.requestedTimeToleranceBefore = .zero
            source.requestedTimeToleranceAfter = .zero
            let middle = segment.count / 2
            let camera = try await source.image(at: film.rate.time(ofFrame: segment.start + middle)).image
            let written = try await exported.image(at: film.rate.time(ofFrame: at + middle)).image
            // The rule, restated: 4096 x 2160 fills a 16:9 film, anything else is whole, and
            // nothing is enlarged.
            let frame = CGSize(width: film.size.width, height: film.size.height)
            let full = segment.clip.width == 4096 && segment.clip.height == 2160 && film.size.width == 3840
            let scale = full ? max(frame.width / 4096, frame.height / 2160)
                : min(1, frame.width / CGFloat(segment.clip.width), frame.height / CGFloat(segment.clip.height))
            let placed = CGSize(width: CGFloat(segment.clip.width) * scale, height: CGFloat(segment.clip.height) * scale)
            let a = points(camera, placed: CGRect(x: (frame.width - placed.width) / 2, y: (frame.height - placed.height) / 2,
                                                   width: placed.width, height: placed.height), in: frame)
            let b = points(written, placed: CGRect(origin: .zero, size: frame), in: frame)
            // The fourth byte of a point is not colour: it stays 0 where nothing is drawn.
            let colour = a.indices.filter { $0 % 4 != 3 }
            let difference = Double(colour.reduce(0) { $0 + Swift.abs(Int(a[$1]) - Int(b[$1])) }) / Double(colour.count)
            check(difference < 4, "export: \(segment.clip.name) \(segment.clip.width)x\(segment.clip.height) "
                + "\(full ? "fills the frame" : "is shown whole"), mean difference from the camera frame "
                + "\(String(format: "%.2f", difference)) of 255")
            at += segment.count
        }
    }

    /// The pictures a file decodes to.
    private func decodedFrames(_ asset: AVAsset) async throws -> Int {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { return 0 }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() {
            if sample.imageBuffer != nil { frames += 1 }
        }
        return frames
    }

    /// The image placed into a frame, on black, scaled to 192 points across: four bytes a point.
    private func points(_ image: CGImage, placed: CGRect, in frame: CGSize) -> [UInt8] {
        let width = 192, height = Int((192 * frame.height / frame.width).rounded())
        let scale = CGFloat(width) / frame.width
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: placed.applying(CGAffineTransform(scaleX: scale, y: scale)))
        }
        return bytes
    }

    private func tags(_ format: CMFormatDescription?) -> String {
        guard let format else { return "none" }
        return [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
                kCMFormatDescriptionExtension_YCbCrMatrix]
            .map { "\(CMFormatDescriptionGetExtension(format, extensionKey: $0) ?? "none" as CFString)" }
            .joined(separator: ", ")
    }
}
