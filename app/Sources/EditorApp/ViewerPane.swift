import AVKit
import Engine
import SwiftUI

struct ViewerPane: View {
    let model: AppModel
    private var viewer: Viewer { model.viewer }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: model.selected?.name ?? (viewer.film == nil ? "Viewer" : "Film"), detail: detail)
            picture.frame(maxWidth: .infinity, maxHeight: .infinity)
            if viewer.state == .ready {
                Transport(viewer: viewer, add: add)
            }
            if let clip = model.selected?.clip { SoundBar(model: model, clip: clip).id(clip.url) }
        }
        .background(Theme.viewer)
    }

    private var add: (() -> Void)? {
        guard model.canAddToTimeline else { return nil }
        return { model.addToTimeline() }
    }

    private var detail: String {
        if let film = viewer.film { return "\(film.size.width)x\(film.size.height), \(framesPerSecond(film.rate))" }
        guard let clip = model.selected?.clip else { return "" }
        return "\(clip.width)x\(clip.height), \(framesPerSecond(clip.rate))"
    }

    @ViewBuilder private var picture: some View {
        if let reason = model.selected?.reason {
            Unreadable(reason: reason, detail: model.selected?.detail)
        } else {
            switch viewer.state {
            case .empty: Empty(text: "No clip chosen")
            case .opening: ProgressView("Opening the clip").controlSize(.small)
            case .ready: PlayerView(viewer: viewer).padding(Theme.padding)
            case .failed(let reason): Unreadable(reason: reason, detail: viewer.failureDetail)
            }
        }
    }
}

/// The plain sentence, and under it the system's message with its codes.
struct Unreadable: View {
    let reason: String
    let detail: String?

    var body: some View {
        VStack(spacing: 0) {
            Empty(text: reason, colour: Theme.error)
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center).textSelection(.enabled)
                    .padding(.horizontal, Theme.padding * 2)
            }
        }
    }
}

/// Scrub bar, play or pause, and the time in minutes, seconds and frames.
struct Transport: View {
    let viewer: Viewer
    /// Puts the clip in the viewer on the timeline; nil when the viewer shows the film.
    let add: (() -> Void)?

    var body: some View {
        VStack(spacing: Theme.space) {
            Slider(
                value: Binding(get: { Double(viewer.frame) }, set: { viewer.seek(toFrame: Int($0.rounded())) }),
                in: 0...Double(max(viewer.frameCount - 1, 1))
            ) { EmptyView() }
            .controlSize(.small)
            ZStack {
                Button {
                    viewer.togglePlay()
                } label: {
                    Image(systemName: viewer.playing ? "pause.fill" : "play.fill").frame(width: 24, height: 18)
                }
                .keyboardShortcut(.space, modifiers: [])
                .help(viewer.playing ? "Pause (space)" : "Play (space)")
                HStack {
                    Text(viewer.rate.timecode(ofFrame: viewer.frame))
                    if let add {
                        Button("Add to Timeline", action: add)
                            .keyboardShortcut("e", modifiers: [])
                            .help("Put the whole clip at the end of the timeline (E)")
                            .padding(.leading, Theme.padding)
                    }
                    Spacer()
                    Text(viewer.rate.timecode(ofFrame: viewer.frameCount)).foregroundStyle(Theme.secondary)
                }
                .font(.system(size: 12))
                .monospacedDigit()
            }
        }
        .padding(Theme.padding)
    }
}

/// The picture alone; the controls are the app's own.
struct PlayerView: NSViewRepresentable {
    let viewer: Viewer

    func makeNSView(context: Context) -> SizedPlayerView {
        let view = SizedPlayerView()
        view.controlsStyle = .none
        view.player = viewer.player
        view.resized = { [weak viewer] size in viewer?.viewSize = size }
        return view
    }

    func updateNSView(_ view: SizedPlayerView, context: Context) {}
}

/// Tells how many pixels the picture area has.
final class SizedPlayerView: AVPlayerView {
    var resized: ((CGSize) -> Void)?

    override func layout() {
        super.layout()
        if window != nil { resized?(convertToBacking(bounds.size)) }
    }
}
