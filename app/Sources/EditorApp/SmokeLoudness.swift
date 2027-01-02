import AVFoundation
import AppKit
import Engine

/// `check-real.sh loudness`: a film of some seconds of real clips, each with the sound the
/// app gives it, exported to `out`. The script measures the file.
extension Smoke.Run {
    mutating func loudnessReal(folder: URL, limit: Int?, out: URL) async throws {
        model.viewer.player.isMuted = true
        model.limit = limit
        model.open(folder)
        try await wait("the folder", seconds: 240) {
            if case .failed = model.folder { true } else if case .read = model.folder { true } else { false }
        }
        await model.matchingTask?.value
        let clips = model.entries.compactMap(\.clip).filter { $0.hasAudio && $0.seconds >= 3 }
        guard let rate = clips.first?.rate else { return check(false, "loudness: the folder has clips with sound") }
        // Those with a recording first, then the others; up to five.
        let chosen = Array((clips.filter { model.sounds.used(for: $0.url) != nil }
            + clips.filter { model.sounds.used(for: $0.url) == nil }).prefix(5))

        var film = Film(rate: rate)
        try film.apply(.sounds(model.sounds))
        for clip in chosen {
            let material = clip.frames(at: rate)
            let count = min(material, Int(8 * rate.perSecond))
            try film.apply(.append(clip, start: (material - count) / 2, count: count))
            print("smoke:        \(clip.name), \(String(format: "%.1f", Double(count) / rate.perSecond)) of "
                + "\(String(format: "%.1f", clip.seconds)) s, "
                + (model.sounds.used(for: clip.url).map { "sound of \($0.recording.lastPathComponent)" } ?? "camera sound"))
        }
        model.useForCheck(film)

        let meter = SoundMeter()
        let export = ExportModel(model: model)
        export.meter = meter
        model.exporting = export
        export.folder = out
        export.name = "loudness"
        check(export.refused == nil, "loudness: \(export.refused ?? "the target is accepted")")
        export.start()
        try await wait("the export", seconds: 600) { !export.running }
        guard case .done(let file, let seconds, _) = export.state else {
            return check(false, "loudness: the export (\(export.state))")
        }
        model.exporting = nil
        print(String(format: "smoke:        exported %.1f s of film in %.1f s", Double(film.frameCount) / rate.perSecond, seconds))

        let composed = try await composition(for: film)
        let mix = await meter.mix(for: composed.sound)
        check(mix.complete, "loudness: every scene was measured")
        var held = 0
        var expected = "file=\(file.path)\ntarget=\(film.levels.target)\npeak=\(film.levels.peak)\n"
        for (number, scene) in mix.scenes.enumerated() {
            let span = composed.sound.sceneSpans[number]
            held += scene.held ? 1 : 0
            print(String(format: "smoke:        scene %d at %.2f to %.2f s: %.2f LUFS, %.2f dBTP, gain %+.2f dB%@",
                         number + 1, span.from, span.to, scene.loudness ?? -.infinity, scene.peak, scene.gain,
                         scene.held ? ", held by the largest gain" : ""))
            expected += "scene=\(span.from) \(span.to - span.from) \((scene.loudness ?? -200) + scene.gain) \(scene.held ? 1 : 0)\n"
        }
        if let shortfall = mix.shortfall { print("smoke:        \(shortfall)") }
        print(String(format: "smoke:        the limiter takes up to %.1f dB",
                     -20 * log10(Double(mix.limiter.min() ?? 1))))
        // No loudness means a silent film, which is left as it is.
        expected += "expected=\(mix.loudness ?? -200)\nheld=\(held)\n"
        try Data(expected.utf8).write(to: out.appendingPathComponent("expected.txt"))

        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("smoke:        largest memory of the app: \(usage.ru_maxrss / 1_000_000) MB")
    }
}
