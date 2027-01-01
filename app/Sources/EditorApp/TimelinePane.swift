import Engine
import SwiftUI

/// The film as clips in a row under a ruler, with the playhead. The whole film fits the
/// width until it is zoomed; then the timeline scrolls.
struct TimelinePane: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            header
            if let notice = model.timelineNotice { Warning(text: notice) }
            if !model.missing.isEmpty || !model.lostRecordings.isEmpty { MissingClipList(model: model) }
            if let film = model.film, !film.segments.isEmpty {
                Tracks(model: model, film: film)
                    .padding(.horizontal, Theme.padding)
                    .padding(.bottom, Theme.space / 2)
            } else {
                Empty(text: "The film has no clips yet.")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // The smoke run clicks while another app may be in front; a person's first click on a
        // window behind only brings it forward, as everywhere on a Mac.
        .allowsWindowActivationEvents(ProcessInfo.processInfo.environment["VE_SMOKE"] == "edit" ? true : nil)
        .background(Theme.panel)
    }

    private var header: some View {
        VStack(spacing: 0) {
            HStack(spacing: Theme.space) {
                Text("Timeline").font(.system(size: 12, weight: .semibold))
                if model.film?.segments.isEmpty == false {
                    Toggle("Snap", isOn: $model.snapping)
                        .toggleStyle(.button)
                        .help("Edges snap to the playhead and to other clips (N)")
                    Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                        .disabled(!model.canZoomOut)
                        .help("Zoom out (Command -)")
                    Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                        .disabled(!model.canZoomIn)
                        .help("Zoom in (Command +)")
                    Button("Fit") { model.zoomToFit() }
                        .disabled(model.zoom == nil)
                        .help("Show the whole film (Command 0)")
                }
                Spacer()
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
            }
            .controlSize(.small)
            .padding(.horizontal, Theme.padding)
            .frame(height: 30)
            Line(vertical: false)
        }
    }

    private var detail: String {
        guard let film = model.film else { return "" }
        // While a clip is trimmed: what it will be.
        if let drag = model.drag, let trim = drag.trim, let segment = film.segment(drag.id) {
            return "\(segment.clip.name)  \u{00B7}  \(film.rate.timecode(ofFrame: trim.count))"
        }
        let count = film.segments.count
        return "\(count) \(count == 1 ? "clip" : "clips")  \u{00B7}  \(film.rate.timecode(ofFrame: film.frameCount))  \u{00B7}  \(framesPerSecond(film.rate))"
    }
}

private let tracksSpace = "tracks"
private let rulerHeight: CGFloat = 22
private let blockHeight: CGFloat = 48

private struct Tracks: View {
    let model: AppModel
    let film: Film
    /// The stretch of the zoomed timeline that is on screen, in its points.
    @State private var visible = CGRect.zero
    @State private var position = ScrollPosition()

    private var width: Double { Double(film.frameCount) * model.framePoints }
    private var scale: TimelineScale { TimelineScale(frameCount: film.frameCount, width: width) }
    /// Nothing far outside the screen is drawn: a zoomed film is very wide.
    private var drawn: ClosedRange<Double> {
        let end = visible.width > 0 ? visible.maxX : model.timelineWidth
        return (visible.minX - 300)...(max(end, visible.minX) + 300)
    }

    var body: some View {
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: Theme.space / 2) {
                    ruler
                    clips
                }
                Playhead(model: model, scale: scale)
            }
            .frame(width: width, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .coordinateSpace(name: tracksSpace)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { visible = $1 }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { model.timelineWidth = $0 }
        .onChange(of: model.framePoints) { reveal(centred: true) }
        .background(PlayheadFollower(model: model) { reveal(centred: false) })
    }

    /// Scrolls so that the playhead is on screen.
    private func reveal(centred: Bool) {
        guard model.zoom != nil, visible.width > 0 else { return }
        let x = scale.x(ofFrame: model.playhead)
        if !centred, x >= visible.minX, x <= visible.maxX - 2 { return }
        let left = centred ? x - visible.width / 2 : x - visible.width / 10
        position.scrollTo(x: min(max(left, 0), max(width - visible.width, 0)))
    }

    private var ruler: some View {
        ZStack(alignment: .topLeading) {
            Theme.window
            ForEach(scale.ticks(rate: film.rate).filter { drawn.contains(scale.x(ofFrame: $0.frame)) }, id: \.frame) { tick in
                HStack(spacing: 3) {
                    Theme.line.frame(width: 1)
                    Text(tick.label).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
                        .fixedSize()
                }
                .offset(x: scale.x(ofFrame: tick.frame))
            }
        }
        .frame(width: width, height: rulerHeight, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { model.movePlayhead(to: scale.frame(atX: $0.location.x)) })
        .help("Click or drag to move the playhead")
        .area("ruler", model)
    }

    private var clips: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { model.select(nil) }
            ForEach(film.placements, id: \.segment.id) { placement in
                ClipBlock(model: model, placement: placement, drawn: drawn)
            }
            if let drag = model.drag, drag.kind == .move, drag.moved != 0 {
                let at = drag.before.flatMap { film.placement($0)?.start } ?? film.frameCount
                Theme.text.frame(width: 2, height: blockHeight + 8)
                    .offset(x: min(scale.x(ofFrame: at), width - 2), y: -4)
                    // Over the dragged clip, which lies over the others.
                    .zIndex(2)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One clip. Its ends are dragged to trim it, the rest of it to move it.
private struct ClipBlock: View {
    let model: AppModel
    let placement: Placement
    let drawn: ClosedRange<Double>

    private var segment: Segment { placement.segment }
    private var selected: Bool { model.selectedSegment == segment.id }
    private var dragged: ClipDrag? { model.drag.flatMap { $0.id == segment.id ? $0 : nil } }

    /// Where the block is drawn, in points: while it is dragged, where the mouse has it.
    private var span: (x: Double, width: Double) {
        let points = model.framePoints
        var start = placement.start, count = segment.count, moved = 0
        if let trim = dragged?.trim {
            if case .trim(.start) = dragged?.kind { start += trim.start - segment.start }
            count = trim.count
        } else if let dragged, dragged.kind == .move {
            moved = dragged.moved
        }
        return (Double(start + moved) * points, Double(count) * points)
    }

    var body: some View {
        let (x, width) = span
        // The part on screen, with the block's own ends where they are on screen.
        let left = max(x, drawn.lowerBound), right = min(x + width, drawn.upperBound)
        if right > left {
            let shown = max(right - left - 1, 1)
            let edge = edgeWidth(width)
            Text(segment.clip.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, min(8, shown / 4))
                .frame(width: shown, height: blockHeight, alignment: .leading)
                .background(colour, in: RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(selected ? Theme.accent : .clear, lineWidth: 2) }
                .clipped()
                .overlay(alignment: .leading) { if x >= left { handle(edge, .leading) } }
                .overlay(alignment: .trailing) { if x + width <= right { handle(edge, .trailing) } }
                .contentShape(Rectangle())
                .gesture(gesture(x: x, width: width))
                .help(segment.clip.name)
                .area("clip-\(segment.id)", model)
                .opacity(dragged?.kind == .move ? 0.75 : 1)
                .offset(x: left)
                .zIndex(dragged == nil ? 0 : 1)
        }
    }

    private var colour: Color {
        model.missing.contains { $0.id == segment.clip.url } ? Theme.warning : Theme.line
    }

    private func edgeWidth(_ width: Double) -> Double { min(8, width / 3) }

    private func handle(_ width: Double, _ side: FrameResizePosition) -> some View {
        (selected ? Theme.accent.opacity(0.8) : Color.clear)
            .frame(width: max(min(width, 5), 1))
            .frame(width: max(width, 1), alignment: side == .leading ? .leading : .trailing)
            .contentShape(Rectangle())
            .pointerStyle(.frameResize(position: side))
    }

    /// A press that stays is a click, which selects.
    private func gesture(x: Double, width: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(tracksSpace))
            .onChanged { value in
                if model.drag?.id != segment.id {
                    guard abs(value.translation.width) >= 3 else { return }
                }
                let from = value.startLocation.x - x, edge = edgeWidth(width)
                let kind: ClipDrag.Kind = from <= edge ? .trim(.start) : from >= width - edge ? .trim(.end) : .move
                model.dragClip(segment.id, kind, points: value.translation.width, x: value.location.x)
            }
            .onEnded { _ in
                if model.drag?.id == segment.id { model.dropClip() } else { model.select(segment.id) }
            }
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

/// Watches the playhead without redrawing the timeline.
private struct PlayheadFollower: View {
    let model: AppModel
    let moved: () -> Void

    var body: some View {
        Color.clear.onChange(of: model.playhead) { moved() }
    }
}
