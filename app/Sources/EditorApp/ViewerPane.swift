import AVKit
import Engine
import SwiftUI

struct ViewerPane: View {
    let model: AppModel
    private var viewer: Viewer { model.viewer }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: model.selected?.name ?? "Viewer", detail: detail)
            picture.frame(maxWidth: .infinity, maxHeight: .infinity)
            if viewer.state == .ready { Transport(viewer: viewer) }
        }
        .background(Theme.viewer)
    }

    private var detail: String {
        guard let clip = model.selected?.clip else { return "" }
        return "\(clip.width)x\(clip.height), \(framesPerSecond(clip.rate))"
    }

    @ViewBuilder private var picture: some View {
        if let reason = model.selected?.reason {
            Empty(text: reason, colour: Theme.error)
        } else {
            switch viewer.state {
            case .empty: Empty(text: "No clip chosen")
            case .opening: ProgressView("Opening the clip").controlSize(.small)
            case .ready: PlayerView(player: viewer.player).padding(Theme.padding)
            case .failed(let reason): Empty(text: reason, colour: Theme.error)
            }
        }
    }
}

/// Scrub bar, play or pause, and the time in minutes, seconds and frames.
struct Transport: View {
    let viewer: Viewer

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
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}
