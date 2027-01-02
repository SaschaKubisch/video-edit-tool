import AppKit
import Engine

enum SoundMatchingState: Equatable {
    case none
    case running(done: Int, total: Int)
    case done
}

/// Matching the sound of the open folder, and the corrections by hand. Every change of a
/// clip's sound is an edit of the engine (`editSound`).
extension AppModel {
    /// Pairs the folder's clips with its recordings, away from the main thread.
    func matchSound(in folder: URL) {
        matchingTask?.cancel()
        recordings = []
        soundNotice = nil
        let clips = entries.compactMap(\.clip)
        matching = .running(done: 0, total: clips.count)
        matchingTask = Task { [weak self] in
            do {
                let files = try recordingFiles(in: folder)
                guard let self, !Task.isCancelled else { return }
                recordings = files
                let found = try await matchSounds(clips, with: files) { done, total in
                    await self.matched(done, of: total)
                }
                try Task.checkCancellation()
                // A folder without it does not make the film forget a recording it cannot find.
                let lost = Set(lostRecordings.map(\.url))
                try editSound(.matched(found.matches.filter { clip, match in
                    match != nil || !lost.contains(sounds[clip]?.match?.recording ?? clip)
                }))
                compared = found.compared
                if !found.unreadable.isEmpty {
                    let names = found.unreadable.map(\.lastPathComponent).joined(separator: ", ")
                    soundNotice = "These recordings cannot be read: \(names)."
                }
                matching = .done
            } catch {
                guard let self, !Task.isCancelled else { return }
                matching = .done
                soundNotice = "The sound could not be matched. \(describe(error))"
            }
        }
    }

    private func matched(_ done: Int, of total: Int) {
        if !Task.isCancelled { matching = .running(done: done, total: total) }
    }

    var matchingText: String {
        if case .running(let done, let total) = matching { "Matching sound \(done) of \(total)" } else { "" }
    }

    /// Another recording for the clip: its offset is measured, then both are kept.
    func chooseRecording(_ recording: URL, for clip: Clip) async {
        soundNotice = nil
        measuring.insert(clip.url)
        let measured = await measureOffset(of: clip, in: recording)
        measuring.remove(clip.url)
        change(.choose(clip: clip.url, recording: recording, measured: measured))
    }

    func chooseRecordingFile(for clip: Clip) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.directoryURL = folder.url
        panel.prompt = "Choose"
        panel.message = "Choose the recording of \(clip.name). It is only read."
        if panel.runModal() == .OK, let url = panel.url { Task { await chooseRecording(url, for: clip) } }
    }

    /// Seconds as typed, with a point or a comma.
    func typeOffset(_ text: String, for clip: Clip) {
        soundNotice = nil
        let typed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let seconds = Double(typed) else {
            soundNotice = "Type the offset in seconds, such as 0.25 or -1.4."
            return
        }
        change(.type(clip: clip.url, offset: seconds))
    }

    func confirmRecording(_ clip: Clip) {
        soundNotice = nil
        change(.confirm(clip: clip.url))
    }

    func backToMatch(_ clip: Clip) {
        soundNotice = nil
        change(.backToMatch(clip: clip.url))
    }

    private func change(_ edit: SoundEdit) {
        do {
            try editSound(edit)
        } catch {
            soundNotice = describe(error)
        }
    }

    /// The viewer is built again when the sound of what it shows has changed.
    func soundChanged() {
        if let shown = viewer.film {
            guard let film, film.clips.contains(where: { shown.sounds.used(for: $0.url) != film.sounds.used(for: $0.url) })
            else { return }
            viewer.show(film: film, at: viewer.frame)
        } else if let clip = selected?.clip, viewer.state != .empty, viewer.sound != sounds.used(for: clip.url) {
            viewer.show(clip, sounds: sounds, colour: colour, at: viewer.frame)
        }
    }
}
