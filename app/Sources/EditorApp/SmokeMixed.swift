import AVFoundation
import AppKit
import Engine
import TestClips

/// `smoke.sh mixed`: a camera clip and a screen recording of another size and frame rate on
/// one timeline. The picture setting is chosen by clicks on the window, undone and redone,
/// and the exported pictures and sound are read back.
extension Smoke.Run {
    mutating func mixed(folder: URL, out: URL) async throws {
        model.viewer.player.isMuted = true
        // A person's key or drag would change the film the run reads (SmokeEdit.swift).
        ignoreOthers()
        model.open(folder)
        try await wait("the clips", seconds: 60) { if case .read = model.folder { true } else { false } }
        func entry(_ name: String) throws -> ClipEntry {
            guard let found = model.entries.first(where: { $0.name == name }), found.clip != nil else {
                throw Failure("no clip \(name)")
            }
            return found
        }
        let screen = try entry("screen.mov"), varying = try entry("varying.mov").clip!
        check(screen.clip!.rate == FrameRate(60, 1) && screen.clip!.width == 3440 && !screen.clip!.variable,
              "mixed: the screen recording is 3440 wide at 60 fps")
        check(screen.gamma?.kind == .converted, "mixed: a screen recording gets no camera look")
        check(varying.variable && varying.rate == FrameRate(60, 1) && varying.frameCount == 120,
              "mixed: a varying frame rate is seen and said, \(varying.frameCount) frames at \(framesPerSecond(varying.rate))")

        for name in ["camera.mov", "screen.mov"] {
            model.selection = try entry(name).url
            try await wait("\(name) in the viewer", seconds: 30) { model.viewer.state == .ready }
            model.addToTimeline()
        }
        check(model.film?.rate == FrameRate(25, 1) && model.film?.segments.map(\.count) == [50, 75]
              && model.timelineNotice == nil,
              "mixed: 2 s of camera and 3 s of screen at 25 fps, \(model.film?.segments.map(\.count) ?? [])")
        // The tones are checked at the level they were recorded at. Switched off before any undo:
        // an edit between an undo and a redo takes the redo steps away.
        model.setLevels { $0 = .off }

        // The playhead in the middle of the recording, and a click on its clip.
        model.movePlayhead(to: 75)
        try await shown()
        guard let block = model.areas["clip-2"] else { throw Failure("the clip is not on screen") }
        try await click(CGPoint(x: block.midX + 20, y: block.midY))
        await settles { model.selectedSegment == 2 }
        check(model.selectedSegment == 2, "mixed: a click selects the recording on the timeline")
        // Film frame 75 is 1 s into the recording: its frame 60.
        var seen = try await viewerPicture()
        check(seen.number(in: CGRect(x: 200, y: 360, width: 3440, height: 1440)) == 60,
              "mixed: as it is, film frame 75 shows frame \(seen.number(in: CGRect(x: 200, y: 360, width: 3440, height: 1440))) of the recording")
        check(seen.isBlack(40, 1080) && seen.isBlack(3800, 1080) && seen.isBlack(1920, 100)
              && seen.isBlack(1920, 2060) && !seen.isBlack(220, 1080) && !seen.isBlack(1920, 380),
              "mixed: as it is, at its own size with black on all four sides")
        try await shot("walkthrough-70-mixed-as-is")

        try await choose(.fit)
        seen = try await viewerPicture()
        check(!seen.isBlack(40, 1080) && seen.isBlack(1920, 100) && seen.isBlack(1920, 2060),
              "mixed: fit fills the width, black above and below")
        try await shot("walkthrough-71-mixed-fit")

        try await choose(.fill)
        seen = try await viewerPicture()
        check(!seen.isBlack(40, 1080) && !seen.isBlack(1920, 20) && !seen.isBlack(1920, 2140),
              "mixed: fill covers the frame")
        try await shot("walkthrough-72-mixed-fill")

        check(model.undoTitle == "Undo Set Picture", "mixed: \(model.undoTitle)")
        try await step(["z"], .maskCommand, to: .fit)
        check(framing() == .fit, "mixed: undo goes back to fit")
        try await step(["z"], .maskCommand, to: .asIs)
        seen = try await viewerPicture()
        check(framing() == .asIs && seen.isBlack(40, 1080) && seen.isBlack(1920, 100),
              "mixed: a second undo shows it at its own size")
        try await shot("walkthrough-73-mixed-undone")

        let first = try await exported("mixed", to: out, shot: "walkthrough-74-mixed-exported")
        try await check(first, framing: .asIs)
        try await crop(first, frame: 75, to: "walkthrough-75-mixed-exported-text")

        // Invariant I2: the viewer's frame is the one in the file.
        model.selection = nil
        model.movePlayhead(to: 75)
        try await shown()
        let viewed = try await viewerPicture(), written = try await frameOfFile(first, 75)
        let off = viewed.difference(from: written)
        check(off < 2, "invariant I2: viewer and export show the same frame, mean difference \(String(format: "%.2f", off)) of 255")
        try await shot("invariant-I2-mixed-one-composition")

        try await step(["z"], [.maskCommand, .maskShift], to: .fit)
        try await step(["z"], [.maskCommand, .maskShift], to: .fill)
        check(framing() == .fill, "mixed: redo twice is fill again")
        let second = try await exported("filled", to: out, shot: nil)
        try await check(second, framing: .fill)
    }

    private func framing() -> Framing? { model.film?.segment(2)?.framing }

    /// A key or a click takes effect when the app gets to it, which on a busy Mac can be
    /// after any pause: wait for the effect itself. The check that follows says if it never came.
    private func settles(_ done: () -> Bool) async {
        try? await wait("the effect", until: done)
    }

    /// Undo or redo by its keys, until the recording has the setting that is expected.
    private func step(_ signs: Set<String>, _ flags: CGEventFlags, to expected: Framing) async throws {
        try await shortcut(signs, flags)
        await settles { framing() == expected }
        try await shown()
    }

    private func shown() async throws {
        // The viewer starts to rebuild at once; give it the turn to say so.
        try await pause(150)
        try await wait("the film in the viewer", seconds: 30) { model.viewer.state == .ready && !model.viewer.seeking }
    }

    /// A click on the segment of the picture setting under the viewer.
    private mutating func choose(_ framing: Framing) async throws {
        guard let picker = model.areas["picture"] else { throw Failure("the picture setting is not on screen") }
        let index = Double(Framing.allCases.firstIndex(of: framing)!)
        // The control's label lies left of its three segments.
        let label = 52.0, segment = (picker.width - label) / 3
        try await click(CGPoint(x: picker.minX + label + segment * (index + 0.5), y: picker.midY))
        await settles { self.framing() == framing }
        try await shown()
        check(self.framing() == framing, "mixed: a click chooses \(framing.rawValue) (\(self.framing()?.rawValue ?? "-"))")
    }

    private func viewerPicture() async throws -> FramePicture {
        guard let composed = model.viewer.composed else { throw Failure("no composition") }
        let generator = AVAssetImageGenerator(asset: composed.composition)
        generator.videoComposition = composed.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return FramePicture(try await generator.image(at: model.viewer.rate.time(ofFrame: model.viewer.frame)).image)
    }

    private mutating func exported(_ name: String, to out: URL, shot shotName: String?) async throws -> URL {
        check(model.film?.levels == .off, "mixed: the sound levels are off for the export")
        let export = ExportModel(model: model)
        model.exporting = export
        try await wait("the export sheet") { window?.attachedSheet != nil }
        export.folder = out
        export.name = name
        export.start()
        try await wait("the export", seconds: 180) { !export.running }
        guard case .done(let file, let seconds, _) = export.state else {
            throw Failure("the export did not finish: \(export.state)")
        }
        print("smoke:        exported \(file.lastPathComponent) in \(String(format: "%.1f", seconds)) s")
        if let shotName { try await shot(shotName) }
        model.exporting = nil
        try await wait("the sheet to close") { window?.attachedSheet == nil }
        return file
    }

    /// The pictures and the sound of the file: the camera clip, then the recording.
    private mutating func check(_ file: URL, framing: Framing) async throws {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            return check(false, "export: the file has video")
        }
        let (size, range) = try await video.load(.naturalSize, .timeRange)
        check(size == CGSize(width: 3840, height: 2160) && abs(range.duration.seconds - 5) < 0.001,
              "export: 3840x2160, \(range.duration.seconds) s")
        func picture(_ frame: Int) async throws -> FramePicture {
            try await frameOfFile(file, frame)
        }
        // The camera clip fills the frame and shows its own frames.
        let whole = CGRect(x: -128, y: 0, width: 4096, height: 2160)
        for frame in [0, 26, 49] {
            let seen = try await picture(frame)
            check(seen.number(in: whole) == frame && !seen.isBlack(20, 1080) && !seen.isBlack(1920, 20),
                  "export: film frame \(frame) is frame \(seen.number(in: whole)) of the camera clip, filling the frame")
        }
        // The recording: film frame 50 + k is k / 25 s into it, its frame k * 12 / 5.
        let scale = framing == .fill ? 1.5 : 1
        let placed = CGRect(x: 1920 - 1720 * scale, y: 1080 - 720 * scale, width: 3440 * scale, height: 1440 * scale)
        for k in [0, 1, 2, 25, 49, 74] {
            let seen = try await picture(50 + k)
            check(seen.number(in: placed) == k * 12 / 5,
                  "export: film frame \(50 + k) shows frame \(seen.number(in: placed)) of the recording, \(k * 12 / 5) is due")
        }
        let seen = try await picture(100)
        var colours: [Int] = []
        for (index, colour) in TestClips.patches.enumerated() {
            let place = TestClips.patchPlaces(index)
            let at = seen.colour(Int(placed.minX + place.midX * placed.width),
                                 Int(placed.minY + place.midY * placed.height))
            colours.append(max(Swift.abs(at.x - colour.x), Swift.abs(at.y - colour.y), Swift.abs(at.z - colour.z)))
        }
        check(colours.allSatisfy { $0 <= 6 }, "export: the recording keeps its colours, off by \(colours) of 255")
        if framing == .fill {
            check(!seen.isBlack(20, 1080) && !seen.isBlack(1920, 20), "export: filled")
        } else {
            check(seen.isBlack(40, 1080) && seen.isBlack(3800, 1080) && seen.isBlack(1920, 100) && seen.isBlack(1920, 2060),
                  "export: at its own size with black all round")
        }
        // Each part has its own sound: a tone of 0.5 from the camera, of 0.12 from the recording.
        let levels = try await loudness(asset, [(0.5, 1.5), (2.5, 4.5)])
        check(Swift.abs(levels[0] - 0.354) < 0.04 && Swift.abs(levels[1] - 0.085) < 0.012,
              "export: the sound of each clip, RMS \(levels.map { String(format: "%.3f", $0) })")
    }

    private func frameOfFile(_ file: URL, _ frame: Int) async throws -> FramePicture {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return FramePicture(try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 25)).image)
    }

    /// The RMS of the left channel between two times.
    private func loudness(_ asset: AVURLAsset, _ stretches: [(Double, Double)]) async throws -> [Double] {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw Failure("no sound") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 2,
            AVSampleRateKey: 48000,
        ])
        reader.add(output)
        reader.startReading()
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = buffer.dataBuffer else { continue }
            var values = [Float](repeating: 0, count: block.dataLength / 4)
            try values.withUnsafeMutableBytes { try block.copyDataBytes(to: $0) }
            samples += values
        }
        return stretches.map { from, to in
            let range = Int(from * 48000)..<min(Int(to * 48000), samples.count / 2)
            let sum = range.reduce(0.0) { $0 + Double(samples[$1 * 2]) * Double(samples[$1 * 2]) }
            return (sum / Double(max(range.count, 1))).squareRoot()
        }
    }

    /// 1280 x 800 pixels of an exported frame as they are, around the small text.
    private func crop(_ file: URL, frame: Int, to name: String) async throws {
        guard let shots else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(value: CMTimeValue(frame), timescale: 25)).image
        guard let part = image.cropping(to: CGRect(x: 1100, y: 460, width: 1280, height: 800)),
              let data = NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:])
        else { throw Failure("no crop") }
        try data.write(to: shots.appendingPathComponent("\(name)-1280x800.png"))
    }
}

/// A frame as points of colour, counted from the top.
struct FramePicture {
    private let width: Int, height: Int
    private var bytes: [UInt8]

    init(_ image: CGImage) {
        width = image.width
        height = image.height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: image.colorSpace!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    func colour(_ x: Int, _ y: Int) -> SIMD3<Int> {
        guard x >= 0, x < width, y >= 0, y < height else { return SIMD3(-1000, -1000, -1000) }
        let at = (y * width + x) * 4
        return SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
    }

    func isBlack(_ x: Int, _ y: Int) -> Bool {
        let c = colour(x, y)
        return max(c.x, c.y, c.z) <= 6
    }

    /// The mean difference of the colour values of two frames of one size.
    func difference(from other: FramePicture) -> Double {
        guard bytes.count == other.bytes.count else { return 255 }
        var sum = 0, count = 0
        for index in bytes.indices where index % 4 != 3 {
            sum += abs(Int(bytes[index]) - Int(other.bytes[index]))
            count += 1
        }
        return Double(sum) / Double(count)
    }

    /// The frame number a generated clip carries, where its picture lies at `placed`.
    func number(in placed: CGRect) -> Int {
        TestClips.numberCells(width: 1000, height: 1000).enumerated().reduce(0) { sum, cell in
            let x = placed.minX + placed.width * CGFloat(cell.element.x.lowerBound + cell.element.x.upperBound) / 2000
            let y = placed.minY + placed.height * CGFloat(cell.element.y.lowerBound + cell.element.y.upperBound) / 2000
            return sum | (colour(Int(x), Int(y)).y > 127 ? 1 << cell.offset : 0)
        }
    }
}
