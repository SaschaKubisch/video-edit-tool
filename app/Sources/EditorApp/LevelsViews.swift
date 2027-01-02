import Engine
import SwiftUI

private func short(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) }

/// Under the viewer, with the film in it: one line that says how the film sounds and how far
/// its levels are measured, and on a click the values, and the crossfade of one cut.
struct LevelsBar: View {
    let model: AppModel
    let film: Film

    private var levels: SoundLevels { film.levels }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space) {
            HStack(spacing: Theme.space) {
                Button {
                    model.levelsShown.toggle()
                } label: {
                    Label("Sound Levels", systemImage: model.levelsShown ? "chevron.down" : "chevron.right")
                }
                .controlSize(.small)
                .help("Loudness, fades and crossfades of the film")
                .area("levels", model)
                Text(summary).foregroundStyle(Theme.secondary).monospacedDigit().lineLimit(1)
                Spacer(minLength: 0)
                if let fraction = model.viewer.measuring {
                    ProgressView().controlSize(.mini)
                    Text("Measuring levels \(Int(fraction * 100))%").monospacedDigit().lineLimit(1).fixedSize()
                }
            }
            if model.levelsShown {
                HStack(spacing: Theme.padding) {
                    Toggle("Even loudness", isOn: Binding(get: { levels.levelled },
                                                          set: { on in model.setLevels { $0.levelled = on } }))
                        .area("levelled", model)
                    field("Target", levels.target, "LUFS", "target") { $0.target = $1 }
                    field("Peak", levels.peak, "dBTP", "peak") { $0.peak = $1 }
                }
                HStack(spacing: Theme.padding) {
                    field("Gain up to", levels.maxGain, "dB", "gain") { $0.maxGain = $1 }
                    field("Fade in", levels.fadeIn, "s", "fade-in") { $0.fadeIn = $1 }
                    field("Fade out", levels.fadeOut, "s", "fade-out") { $0.fadeOut = $1 }
                }
                HStack(spacing: Theme.padding) {
                    field("Crossfade", levels.crossfade, "s", "crossfade") { $0.crossfade = $1 }
                    cut
                }
            }
            if let short = model.viewer.levelsShort {
                Text(short).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let notice = model.levelsNotice ?? model.viewer.levelsProblem {
                Text(notice).foregroundStyle(Theme.error).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.padding)
        .padding(.bottom, Theme.padding)
    }

    private var summary: String {
        let loudness = levels.levelled ? "\(short(levels.target)) LUFS" : "as recorded"
        return "\(loudness), fades \(short(levels.fadeIn)) s and \(short(levels.fadeOut)) s, crossfade \(short(levels.crossfade)) s"
    }

    /// The cut before the selected clip of the timeline, else before the one on screen.
    @ViewBuilder private var cut: some View {
        if let segment = model.framingSubject {
            if segment.id == film.segments.first?.id {
                Text("No cut before \(segment.clip.name).").foregroundStyle(Theme.secondary).lineLimit(1)
            } else if film.continues(segment.id) {
                Text("\(segment.clip.name) goes on from the clip before: no crossfade.")
                    .foregroundStyle(Theme.secondary).lineLimit(2)
            } else {
                NumberField(label: "Cut before \(segment.clip.name)", value: segment.crossfade ?? levels.crossfade,
                            unit: "s", name: "cut", model: model) { model.setCrossfade($0, of: segment.id) }
                    .id(segment.id)
                if segment.crossfade != nil {
                    Button("As the Film") { model.setCrossfade(nil, of: segment.id) }
                        .controlSize(.small)
                        .help("This cut takes the film's crossfade again")
                        .area("as-the-film", model)
                }
            }
        }
    }

    private func field(_ label: String, _ value: Double, _ unit: String, _ name: String,
                       _ change: @escaping (inout SoundLevels, Double) -> Void) -> some View {
        NumberField(label: label, value: value, unit: unit, name: name, model: model) { typed in
            model.setLevels { change(&$0, typed) }
        }
    }
}

/// A number that is taken on Return or when the field is left.
private struct NumberField: View {
    let label: String
    let value: Double
    let unit: String
    let name: String
    let model: AppModel
    let set: (Double) -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(label).lineLimit(1).truncationMode(.middle)
            TextField(label, text: $typed)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 48)
                .monospacedDigit()
                .focused($focused)
                // Leaving the field takes the value; Return leaves it, so that the keys of
                // the timeline work again.
                .onSubmit { focused = false }
                .onChange(of: focused) { if !focused { take() } }
                .area("field-\(name)", model)
            Text(unit).foregroundStyle(Theme.secondary)
        }
        .onChange(of: value, initial: true) { typed = short(value) }
    }

    private func take() {
        guard typed != short(value) else { return }
        let text = typed
        // What the film takes comes back through `value`; a refused text does not stay.
        typed = short(value)
        if let number = Double(text.replacingOccurrences(of: ",", with: ".")) {
            set(number)
        } else {
            model.levelsNotice = "\(label) needs a number."
        }
    }
}
