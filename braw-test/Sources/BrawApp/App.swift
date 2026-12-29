import AVKit
import BrawKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct BrawApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    @StateObject private var model = Model()

    init() { registerProfessionalFormats() }

    var body: some Scene {
        Window("BRAW test", id: "main") {
            ContentView(model: model).task { await model.smokeTestIfAsked() }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class Model: ObservableObject {
    static let defaultLUT = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT/Blackmagic Design/Blackmagic Gen 5 Film to Video.cube"

    @Published var a: URL?
    @Published var b: URL?
    @Published var wav: URL?
    @Published var lut: URL? = FileManager.default.fileExists(atPath: defaultLUT) ? URL(fileURLWithPath: defaultLUT) : nil
    @Published var offset = 0.0
    @Published var status = "Drop or choose two clips."
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published var busy = false
    let player = AVPlayer()
    private var cut: Cut?
    private var scrubbing = false
    private var loading: Task<Void, Never>?

    init() {
        player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.scrubbing else { return }
                self.position = time.seconds
            }
        }
    }

    /// Rebuilds the composition after any input changed.
    func reload() {
        loading?.cancel()
        cut = nil
        duration = 0
        player.replaceCurrentItem(with: nil)
        guard let a, let b else { return }
        var request = CutRequest(a: a, b: b)
        request.lut = lut
        request.wav = wav
        request.offset = wav == nil ? 0 : offset
        status = "Loading..."
        loading = Task {
            do {
                let cut = try await Cut(request)
                if Task.isCancelled { return }
                let item = AVPlayerItem(asset: cut.composition)
                item.videoComposition = cut.videoComposition
                player.replaceCurrentItem(with: item)
                self.cut = cut
                duration = cut.duration.seconds
                position = 0
                status = "\(cut.frameCount) frames, \(Int(cut.size.width))x\(Int(cut.size.height))"
            } catch {
                if !Task.isCancelled { status = describe(error) }
            }
        }
    }

    var ready: Bool { cut != nil && !busy }

    func togglePlay() {
        if player.rate != 0 {
            player.pause()
        } else {
            if position >= duration - 0.1 { player.seek(to: .zero) }
            player.play()
        }
    }

    func scrub(editing: Bool) { scrubbing = editing }

    func seek(_ seconds: Double) {
        position = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 48000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func export() {
        guard let cut else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "cut.mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard url != a, url != b else { status = "Do not overwrite a source."; return }
        busy = true
        status = "Exporting..."
        Task {
            do {
                try await cut.export(to: url)
                let check = try await OutputCheck(url)
                let problems = check.problems(expected: cut)
                status = problems.isEmpty ? "Exported: \(check)" : "Export check failed: \(problems.joined(separator: "; "))"
            } catch {
                status = describe(error)
            }
            busy = false
        }
    }

    /// With SMOKE_A and SMOKE_B set: load, play for a moment, print what happened, quit.
    /// (Environment, not arguments: AppKit treats file arguments as "open this document".)
    func smokeTestIfAsked() async {
        let environment = ProcessInfo.processInfo.environment
        guard let first = environment["SMOKE_A"], let second = environment["SMOKE_B"] else { return }
        a = URL(fileURLWithPath: first)
        b = URL(fileURLWithPath: second)
        lut = nil
        reload()
        await loading?.value
        if cut != nil {
            player.isMuted = true
            player.play()
            try? await Task.sleep(for: .seconds(1.5))
        }
        let time = player.currentTime().seconds
        let ok = cut != nil && time > 0.5
        print("smoke: status \"\(status)\", player time \(String(format: "%.2f", time)) s after 1.5 s of play: \(ok ? "OK" : "FAILED")")
        fflush(stdout)
        exit(ok ? 0 : 1)
    }
}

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

struct FileSlot: View {
    let title: String
    let url: URL?
    let set: (URL?) -> Void

    var body: some View {
        HStack {
            Text(title).frame(width: 40, alignment: .leading)
            Text(url?.lastPathComponent ?? "drop a file here").foregroundStyle(url == nil ? .secondary : .primary)
            Spacer()
            Button("Choose") {
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK { set(panel.url) }
            }
            if url != nil { Button("Clear") { set(nil) } }
        }
        .padding(6)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .dropDestination(for: URL.self) { urls, _ in
            guard let first = urls.first else { return false }
            set(first)
            return true
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 8) {
            FileSlot(title: "A", url: model.a) { model.a = $0; model.reload() }
            FileSlot(title: "B", url: model.b) { model.b = $0; model.reload() }
            FileSlot(title: "WAV", url: model.wav) { model.wav = $0; model.reload() }
            FileSlot(title: "LUT", url: model.lut) { model.lut = $0; model.reload() }
            HStack {
                Text("WAV offset, seconds (t_audio - t_video)")
                TextField("0", value: $model.offset, format: .number).frame(width: 80).onSubmit { model.reload() }
                Spacer()
            }
            PlayerView(player: model.player).frame(minWidth: 640, minHeight: 360)
            HStack {
                Button("Play / Pause") { model.togglePlay() }.keyboardShortcut(.space, modifiers: [])
                Slider(
                    value: Binding(get: { model.position }, set: { model.seek($0) }),
                    in: 0...max(model.duration, 0.001),
                    onEditingChanged: { model.scrub(editing: $0) })
                Text(String(format: "%.2f / %.2f s", model.position, model.duration)).monospacedDigit()
                Button("Export") { model.export() }
            }
            .disabled(!model.ready)
            Text(model.status).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .padding()
    }
}
