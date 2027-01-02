import Engine
import SwiftUI

/// What the file says about a clip and what the user said, in words.
@MainActor private func colourWords(_ model: AppModel, _ clip: Clip) -> String {
    switch model.colour.chosen[clip.url] {
    case .log: return "Camera log, set by you: the film look is applied"
    case .asRecorded: return "Not log, set by you: shown as recorded"
    case nil: break
    }
    guard let gamma = model.gamma(of: clip.url) else { return "Reading the colours" }
    switch gamma.kind {
    case .log: return "Camera log (\(gamma.note)): the film look is applied"
    case .converted: return "Already converted (\(gamma.note)): no look"
    case .unknown: return "Colour unknown (\(gamma.note)): shown as recorded"
    }
}

@MainActor private func asksAbout(_ model: AppModel, _ url: URL) -> Bool {
    model.colour.chosen[url] == nil && model.gamma(of: url)?.kind == .unknown
}

/// Under a clip of the list, only where there is something to say.
struct ColourLine: View {
    let model: AppModel
    let entry: ClipEntry

    var body: some View {
        if asksAbout(model, entry.url) {
            Text("Colour unknown: is it camera log?").font(.system(size: 11)).foregroundStyle(Theme.accent)
        } else if let use = model.colour.chosen[entry.url] {
            Text(use == .log ? "Camera log, set by you" : "Not log, set by you")
                .font(.system(size: 11)).foregroundStyle(Theme.secondary)
        }
    }
}

/// Under the viewer: the colour of the clip, the question when it is unknown, and the film's
/// looks.
struct ColourBar: View {
    let model: AppModel
    let clip: Clip

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.space) {
            if asksAbout(model, clip.url) {
                HStack(spacing: Theme.space) {
                    Text("\(clip.name): \(colourWords(model, clip)). Is it camera log?")
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Camera Log") { model.setColour(.log, of: clip) }
                    Button("Not Log") { model.setColour(.asRecorded, of: clip) }
                }
                .padding(Theme.space)
                .background(Theme.warning)
            } else {
                Text(colourWords(model, clip)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.space) {
                Menu("This Clip") {
                    choice("As the File Says", nil)
                    choice("Camera Log", .log)
                    choice("Not Log", .asRecorded)
                }
                .fixedSize()
                .help("Say whether this clip is camera log")
                Menu("Film Look: \(model.colour.base.name)") {
                    ForEach(BaseLook.allCases, id: \.self) { look in
                        Toggle(look.name, isOn: Binding(get: { model.colour.base == look },
                                                        set: { if $0 { model.setBaseLook(look) } }))
                    }
                }
                .fixedSize()
                .help("The look of every camera log clip of the film")
                Menu(model.colour.creative.map { "LUT: \($0.lastPathComponent)" } ?? "LUT: None") {
                    Button("Choose LUT...") { model.chooseCreative() }
                    Button("Remove LUT") { model.setCreative(nil) }.disabled(model.colour.creative == nil)
                }
                .help("One more LUT of yours, on camera log clips, after the film look")
            }
            if let notice = model.colourNotice { Text(notice).foregroundStyle(Theme.error) }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.padding)
        .padding(.bottom, Theme.padding)
    }

    private func choice(_ title: String, _ use: ClipColour?) -> some View {
        Toggle(title, isOn: Binding(get: { model.colour.chosen[clip.url] == use },
                                    set: { if $0 { model.setColour(use, of: clip) } }))
    }
}
