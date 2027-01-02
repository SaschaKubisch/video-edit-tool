import Engine
import SwiftUI

/// Under the viewer, with the film in it: how the picture of one clip of the timeline goes
/// into the frame (Framing.swift), and what that does to it.
struct PictureBar: View {
    let model: AppModel
    let film: Film
    let segment: Segment

    var body: some View {
        HStack(spacing: Theme.space) {
            Picker("Picture", selection: Binding(get: { segment.framing },
                                                 set: { model.setFraming($0, of: segment.id) })) {
                Text("As It Is").tag(Framing.asIs)
                Text("Fit").tag(Framing.fit)
                Text("Fill").tag(Framing.fill)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("How this clip of the timeline goes into the frame")
            .area("picture", model)
            Text(pictureWords(segment, in: film.size))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.padding)
        .padding(.bottom, Theme.padding)
    }
}

/// What the setting does to this picture in this frame.
func pictureWords(_ segment: Segment, in frame: FrameSize) -> String {
    let clip = segment.clip
    let scale = framingScale(width: clip.width, height: clip.height, in: frame, segment.framing)
    let width = Int((Double(clip.width) * scale).rounded()), height = Int((Double(clip.height) * scale).rounded())
    let size = scale == 1 ? "at its own size" : "\(scale < 1 ? "reduced" : "enlarged") to \(width)x\(height)"
    var effects: [String] = []
    if width > frame.width { effects.append("sides cut") }
    if height > frame.height { effects.append("top and bottom cut") }
    if width < frame.width, height < frame.height {
        effects.append("black all round")
    } else if width < frame.width {
        effects.append("black left and right")
    } else if height < frame.height {
        effects.append("black above and below")
    }
    return "\(clip.name): " + ([size] + effects).joined(separator: ", ")
}
