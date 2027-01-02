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
            if let film = viewer.film, let segment = model.framingSubject {
                PictureBar(model: model, film: film, segment: segment)
            }
            if viewer.film != nil, let film = model.film { LevelsBar(model: model, film: film) }
            if let clip = model.colourSubject { ColourBar(model: model, clip: clip) }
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

    /// The player view stays for as long as the viewer does; the other states lie over it.
    /// A new player view for each clip crashes the app: AVKit lets go of the old one late and
    /// then fails to stop watching the player, which has moved on to the next clip.
    private var picture: some View {
        ZStack {
            PlayerView(viewer: viewer).padding(Theme.padding).opacity(showsPlayer ? 1 : 0)
            state.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var showsPlayer: Bool { viewer.state == .ready && model.selected?.reason == nil }

    @ViewBuilder private var state: some View {
        if let reason = model.selected?.reason {
            Unreadable(reason: reason, detail: model.selected?.detail)
        } else {
            switch viewer.state {
            case .empty: Empty(text: "No clip chosen")
            case .opening: ProgressView("Opening the clip").controlSize(.small)
            case .ready: EmptyView()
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
        // Only the size with the transport bar under it counts: while a clip opens the picture
        // area is taller, and the film would be set to a new size twice for each clip.
        view.resized = { [weak viewer] size in
            if viewer?.state == .ready { viewer?.viewSize = size }
        }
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
