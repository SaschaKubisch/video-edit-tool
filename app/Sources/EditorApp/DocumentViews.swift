import AppKit
import Engine
import SwiftUI

/// Gives the window a view sits in.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow) -> Void

    final class Probe: NSView {
        var found: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Not while SwiftUI is still laying out.
            DispatchQueue.main.async { [weak self] in
                if let self, let window = self.window { self.found?(window) }
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.found = found
        return view
    }

    func updateNSView(_ view: Probe, context: Context) {}
}

/// The clips of the film whose files are gone, above the timeline.
struct MissingClipList: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(model.missing.count == 1 ? "1 clip cannot be found." : "\(model.missing.count) clips cannot be found.")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Find Clips...") { model.chooseClipFolder() }.controlSize(.small)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let notice = model.searchNotice { Text(notice) }
                    ForEach(model.missing) { Text("\($0.clip.name): \($0.reason)").help("\($0.clip.url.path)") }
                }
                .font(.system(size: 11))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 30)
        }
        .padding(.horizontal, Theme.padding)
        .padding(.vertical, Theme.space / 2)
        .background(Theme.warning)
    }
}

/// An old version of the film, in the version browser: what is in it, to choose by.
struct VersionView: View {
    let film: Film?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let film {
                Text("\(film.size.width)x\(film.size.height), \(framesPerSecond(film.rate)), "
                    + film.rate.timecode(ofFrame: film.frameCount))
                    .font(.system(size: 13, weight: .semibold))
                ForEach(film.placements.indices, id: \.self) { index in
                    let placement = film.placements[index]
                    Text("\(film.rate.timecode(ofFrame: placement.start))  \(placement.segment.clip.name)")
                }
            } else {
                Text("The film has no clips.")
            }
        }
        .font(.system(size: 12))
        .monospacedDigit()
        .padding(Theme.padding * 2)
        .frame(minWidth: 480, minHeight: 320, alignment: .topLeading)
    }
}
