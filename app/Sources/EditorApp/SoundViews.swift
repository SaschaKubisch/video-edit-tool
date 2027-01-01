import Engine
import SwiftUI

private func seconds(_ offset: Double) -> String { String(format: "%+.3f s", offset) }

/// The sound of a clip in words. `failed` marks an offset that could not be measured.
@MainActor
func soundWords(_ model: AppModel, _ clip: Clip) -> (text: String, failed: Bool)? {
    if model.measuring.contains(clip.url) { return ("Measuring the offset", false) }
    guard let sound = model.sounds[clip.url] else {
        return model.matchingText.isEmpty ? nil : ("Matching the sound", false)
    }
    guard let recording = sound.recording else { return ("No recording: camera sound", false) }
    let name = recording.lastPathComponent
    guard let offset = sound.offset else { return ("\(name): offset failed, camera sound", true) }
    var words = "\(name)  \(seconds(offset))"
    if sound.hand?.typed != nil { words += " typed" }
    if sound.isUnconfirmed {
        words += "  \u{00B7}  uncertain: camera sound"
    } else if let match = sound.match, match.recording == recording {
        words += match.isUncertain ? "  \u{00B7}  confirmed by you"
            : "  \u{00B7}  certainty \(Int((match.certainty * 100).rounded()))%"
    } else {
        words += "  \u{00B7}  chosen by hand"
    }
    return (words, false)
}

/// Under a row of the clip list.
struct SoundLine: View {
    let model: AppModel
    let entry: ClipEntry

    var body: some View {
        if let clip = entry.clip, let words = soundWords(model, clip) {
            Text(words.text)
                .font(.system(size: 11))
                .foregroundStyle(words.failed ? Theme.error : Theme.secondary)
                .monospacedDigit()
                .lineLimit(2)
                .help(model.sounds[clip.url]?.measured?.reason ?? words.text)
            if model.sounds[clip.url]?.isUnconfirmed == true {
                ConfirmButton(model: model, clip: clip).controlSize(.small)
            }
        }
    }
}

/// Takes the uncertain recording of a clip.
struct ConfirmButton: View {
    let model: AppModel
    let clip: Clip

    var body: some View {
        Button("Use This Recording") { model.confirmRecording(clip) }
            .help("The film plays the camera sound until you confirm this recording")
    }
}

/// Under the viewer: the sound of the chosen clip, and the corrections by hand.
struct SoundBar: View {
    let model: AppModel
    let clip: Clip
    @State private var typed = ""

    private var sound: ClipSound? { model.sounds[clip.url] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space) {
            if let words = soundWords(model, clip) {
                Text(words.failed ? "\(words.text). \(sound?.measured?.reason ?? "")" : "Sound: \(words.text)")
                    .foregroundStyle(words.failed ? Theme.error : Theme.text)
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.space) {
                if sound?.isUnconfirmed == true { ConfirmButton(model: model, clip: clip) }
                Menu("Recording") {
                    ForEach(model.recordings, id: \.self) { file in
                        Button(file.lastPathComponent) { Task { await model.chooseRecording(file, for: clip) } }
                    }
                    if !model.recordings.isEmpty { Divider() }
                    Button("Other File...") { model.chooseRecordingFile(for: clip) }
                }
                .fixedSize()
                .help("Choose another recording for this clip")
                TextField("Offset in s", text: $typed)
                    .frame(width: 90)
                    .onSubmit(set)
                    .help("Audio time minus video time, in seconds")
                    .disabled(sound?.recording == nil)
                Button("Set Offset", action: set).disabled(sound?.recording == nil || typed.isEmpty)
                if let hand = sound?.hand {
                    let confirmed = hand.typed == nil && hand.recording == sound?.match?.recording
                        && sound?.match?.isUncertain == true
                    Button(confirmed ? "Undo Confirmation" : "Use the Match") { model.backToMatch(clip) }
                        .help("Drop what was set by hand")
                }
            }
            if let notice = model.soundNotice { Text(notice).foregroundStyle(Theme.error) }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.padding)
        .padding(.bottom, Theme.padding)
    }

    private func set() {
        guard !typed.isEmpty else { return }
        model.typeOffset(typed, for: clip)
        if model.soundNotice == nil { typed = "" }
    }
}
