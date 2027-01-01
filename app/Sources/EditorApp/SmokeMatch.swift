import AVFoundation
import AppKit
import Engine

/// The sound matching on real recordings.
extension Smoke.Run {
    /// Opens the folder, waits for the matching, prints what was found for each clip, then
    /// exports a few seconds of one matched clip to `out` and checks that the file carries
    /// the recording at the measured place. The folder is only read; the export is removed.
    mutating func matchReal(folder: URL, limit: Int?, out: URL) async throws {
        model.limit = limit
        let start = ContinuousClock.now
        model.open(folder)
        try await wait("the folder", seconds: 600) {
            if case .failed = model.folder { true } else if case .read = model.folder { true } else { false }
        }
        guard case .read = model.folder else { return check(false, "match: the folder is read (\(model.folder))") }
        let read = (ContinuousClock.now - start) / .seconds(1)
        let began = ContinuousClock.now
        let stall = try await waitForMatching(seconds: 1500)
        let clips = model.entries.compactMap(\.clip)
        print(String(format: "smoke:        %d clips read in %.1f s, %d recordings, matched in %.1f s, longest stall of the main thread %.2f s",
                     clips.count, read, model.recordings.count, (ContinuousClock.now - began) / .seconds(1), stall))
        check(!model.recordings.isEmpty, "match: the folder has recordings (\(model.recordings.count))")
        check(model.soundNotice == nil, "match: \(model.soundNotice ?? "every recording can be read")")
        // What the pieces found in every pair that was measured.
        for pair in model.compared {
            print(String(format: "pieces: %@ %@ %d of %d at %+.4f%@", pair.clip.lastPathComponent,
                         pair.recording.lastPathComponent, pair.agreement.agreeing, pair.agreement.pieces,
                         pair.agreement.seconds ?? .nan, pair.sure ? " sure" : ""))
        }

        var measured = 0, failed = 0, without = 0
        for clip in clips {
            guard let sound = model.sounds[clip.url], let match = sound.match else {
                without += 1
                print("smoke:        \(clip.name): no recording")
                continue
            }
            if let offset = match.measured.seconds {
                measured += 1
                print(String(format: "match: %@ %@ offset %+.4f certainty %.2f%@", clip.name,
                             match.recording.lastPathComponent, offset, match.certainty,
                             match.isUncertain ? " uncertain" : ""))
            } else {
                failed += 1
                print("match: \(clip.name) \(match.recording.lastPathComponent) failed: \(match.measured.reason ?? "")")
            }
        }
        check(model.entries.allSatisfy { model.sounds[$0.url] != nil || $0.clip == nil },
              "match: every clip is measured, failed or named as without a recording")
        check(measured > 0, "match: \(measured) offsets measured, \(failed) failed, \(without) clips without a recording")

        // The most certain clips that are long enough, one export.
        let long = clips.compactMap { clip -> (Clip, UsedSound, Double)? in
            guard let used = model.sounds.used(for: clip.url), clip.seconds > 8 + abs(used.offset) else { return nil }
            return (clip, used, model.sounds[clip.url]?.match?.certainty ?? 0)
        }
        guard let (clip, used, _) = long.max(by: { $0.2 < $1.2 }) else {
            return check(false, "match: a matched clip long enough to export")
        }
        let perSecond = clip.rate.perSecond
        let first = Int((max(1, 0.5 - used.offset) * perSecond).rounded(.up)), count = Int((4 * perSecond).rounded())
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: first, count: count))
        try film.apply(.sounds(model.sounds))
        let target = out.appendingPathComponent("match.mp4")
        try await export(film, to: target, protecting: [folder])
        let from = Double(first) / perSecond + used.offset
        // The camera heard the same scene, so it is alike too: the export must be clearly
        // more like the recording than the camera sound is.
        let written = try await soundAgreement(of: target, with: used.recording, from: from, seconds: 3.9)
        let camera = try await soundAgreement(of: clip.url, at: Double(first) / perSecond, with: used.recording,
                                              from: from, seconds: 3.9)
        print(String(format: "smoke:        export against recording: likeness %.3f at a shift of %+.4f s; camera against recording: %.3f at %+.4f s",
                     written.likeness, written.shift, camera.likeness, camera.shift))
        check(abs(written.shift) <= 0.001 && written.likeness > 0.8 && written.likeness > camera.likeness + 0.1,
              "match: the export of \(clip.name) carries \(used.recording.lastPathComponent) from "
                  + "\(String(format: "%.3f", from)) s")
        try FileManager.default.removeItem(at: target)
    }
}
