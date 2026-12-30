import Engine
import SwiftUI

/// The film as clips in a row under a ruler, with the playhead. The whole film fits the width.
struct TimelinePane: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "Timeline", detail: detail)
            if let notice = model.timelineNotice { Warning(text: notice) }
            if !model.missing.isEmpty || !model.lostRecordings.isEmpty { MissingClipList(model: model) }
            if let film = model.film {
                GeometryReader { area in
                    tracks(film, TimelineScale(frameCount: film.frameCount, width: area.size.width))
                }
                .padding(.horizontal, Theme.padding)
                .padding(.bottom, Theme.padding)
            } else {
                Empty(text: "The film has no clips yet.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.panel)
    }

    private var detail: String {
        guard let film = model.film else { return "" }
        let count = film.segments.count
        return "\(count) \(count == 1 ? "clip" : "clips")  \u{00B7}  \(film.rate.timecode(ofFrame: film.frameCount))  \u{00B7}  \(framesPerSecond(film.rate))"
    }

    private func tracks(_ film: Film, _ scale: TimelineScale) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: Theme.space / 2) {
                ruler(film, scale)
                ZStack(alignment: .topLeading) {
                    ForEach(film.placements.indices, id: \.self) { index in
                        let placement = film.placements[index]
                        block(placement, width: scale.x(ofFrame: placement.segment.count))
                            .offset(x: scale.x(ofFrame: placement.start))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Playhead(model: model, scale: scale)
        }
    }

    private func ruler(_ film: Film, _ scale: TimelineScale) -> some View {
        ZStack(alignment: .topLeading) {
            Theme.window
            ForEach(scale.ticks(rate: film.rate), id: \.frame) { tick in
                HStack(spacing: 3) {
                    Theme.line.frame(width: 1)
                    Text(tick.label).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
                        .fixedSize()
                }
                .offset(x: scale.x(ofFrame: tick.frame))
            }
        }
        .frame(height: 22)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { model.movePlayhead(to: scale.frame(atX: $0.location.x)) })
        .help("Click or drag to move the playhead")
    }

    private func block(_ placement: Placement, width: Double) -> some View {
        Text(placement.segment.clip.name)
            .font(.system(size: 11))
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 6)
            .frame(width: max(width - 1, 1), height: 48, alignment: .leading)
            .background(model.missing.contains { $0.id == placement.segment.clip.url } ? Theme.warning : Theme.line,
                        in: RoundedRectangle(cornerRadius: 4))
            .clipped()
            .help(placement.segment.clip.name)
    }
}

/// On its own, so that a moving playhead does not redraw the clips.
private struct Playhead: View {
    let model: AppModel
    let scale: TimelineScale

    var body: some View {
        Theme.accent.frame(width: 2)
            .offset(x: scale.x(ofFrame: model.playhead) - 1)
            .allowsHitTesting(false)
    }
}
