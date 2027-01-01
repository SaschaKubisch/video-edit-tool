import Engine
import SwiftUI

/// Size, file name, folder, progress and cancel (wireframe option A, screen S12, as far as
/// the app can do it).
struct ExportSheet: View {
    @Bindable var export: ExportModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.padding) {
            Text("Export film").font(.system(size: 13, weight: .semibold))
            Text(summary).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
            Grid(alignment: .leading, horizontalSpacing: Theme.padding, verticalSpacing: Theme.padding) {
                GridRow {
                    Text("Size")
                    Picker("Size", selection: $export.size) {
                        ForEach(sizes, id: \.width) { Text(verbatim: "\($0.width) x \($0.height)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Text("File name")
                    HStack(spacing: Theme.space) {
                        TextField("File name", text: $export.name).textFieldStyle(.roundedBorder)
                        Text(".mp4").foregroundStyle(Theme.secondary)
                    }
                }
                GridRow {
                    Text("Folder")
                    HStack(spacing: Theme.space) {
                        Text((export.folder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Choose Folder") { export.chooseFolder() }
                    }
                }
            }
            .disabled(export.running)
            if let note = export.colourNote {
                Text(note).font(.system(size: 11)).padding(Theme.space).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
            status.frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
            HStack {
                Spacer()
                if export.running {
                    Button("Cancel Export") { export.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Close") { close() }.keyboardShortcut(.cancelAction)
                    Button(export.replaces ? "Replace" : "Export") { export.start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(export.refused != nil)
                }
            }
        }
        .font(.system(size: 13))
        .padding(Theme.padding * 2)
        .frame(width: 520)
        .background(Theme.panel)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .interactiveDismissDisabled(export.running)
        .onChange(of: export.name) { export.changed() }
        .onChange(of: export.size) { export.changed() }
    }

    private var sizes: [FrameSize] {
        let offered = [FrameSize.new, FrameSize(width: 4096, height: 2160)]
        return offered.contains(export.size) ? offered : offered + [export.size]
    }

    private var summary: String {
        guard let film = export.film else { return "" }
        return "\(film.rate.timecode(ofFrame: film.frameCount)), \(framesPerSecond(film.rate)). "
            + "H.264 at about \(exportVideoBitRate / 1_000_000) Mbit/s, stereo sound, about "
            + exportBytes(film).formatted(.byteCount(style: .file)) + "."
    }

    @ViewBuilder private var status: some View {
        switch export.state {
        case .measuring(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                Text("Measuring the sound levels, \(Int(fraction * 100)) percent").font(.system(size: 11))
                    .foregroundStyle(Theme.secondary).monospacedDigit()
            }
        case .running(let fraction):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: fraction)
                Text("Exporting, \(Int(fraction * 100)) percent").font(.system(size: 11))
                    .foregroundStyle(Theme.secondary).monospacedDigit()
            }
        case .done(let file, let seconds, let bytes):
            message("Exported \(file.lastPathComponent): "
                + "\(Int64(bytes).formatted(.byteCount(style: .file))) in \(String(format: "%.1f", seconds)) s.")
        case .failed(let reason):
            message(reason, colour: Theme.error)
        case .stopped, .ready:
            if let reason = export.refused {
                message(reason, colour: Theme.error)
            } else if export.state == .stopped {
                message("The export was cancelled. No film was written.")
            } else if export.replaces {
                message("\(export.target.lastPathComponent) exists already. Replace writes over it.")
            }
        }
    }

    private func message(_ text: String, colour: Color = Theme.secondary) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(colour).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
