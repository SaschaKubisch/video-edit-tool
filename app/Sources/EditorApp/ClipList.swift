import Engine
import SwiftUI

struct ClipList: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "Clips", detail: progress)
            if let notice = model.notice { Warning(text: notice) }
            if let problem = model.extensionProblem { Warning(text: problem.message) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.panel)
    }

    private var progress: String {
        if case .reading(_, let total) = model.folder, total > 0 { "Reading \(model.entries.count) of \(total)" } else { model.matchingText }
    }

    @ViewBuilder private var content: some View {
        switch model.folder {
        case .none:
            VStack(spacing: Theme.space) {
                Empty(text: "Drop a folder of recordings here")
                Button("Open Folder") { model.chooseFolder() }
            }
        case .failed(let url, let reason):
            Empty(text: "\(url.lastPathComponent) cannot be read.\n\n\(reason)", colour: Theme.error)
        case .read where model.entries.isEmpty:
            Empty(text: "No .braw, .mov or .mp4 files in this folder")
        case .reading where model.entries.isEmpty:
            ProgressView("Reading the folder").controlSize(.small)
        default:
            List(model.entries, selection: $model.selection) { entry in
                VStack(alignment: .leading, spacing: 0) {
                    ClipRow(entry: entry)
                    ColourLine(model: model, entry: entry)
                    SoundLine(model: model, entry: entry)
                }
                .tag(entry.url)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

struct ClipRow: View {
    let entry: ClipEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            if let clip = entry.clip {
                Text(details(clip)).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
                if clip.variable {
                    Text("Variable frame rate: each picture is shown at its own time")
                        .font(.system(size: 11)).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(entry.reason ?? "").font(.system(size: 11)).foregroundStyle(Theme.error).lineLimit(3)
            }
        }
        .padding(.vertical, 2)
        .help(entry.detail ?? entry.reason ?? entry.name)
    }

    private func details(_ clip: Clip) -> String {
        "\(clip.rate.timecode(ofFrame: clip.frameCount))  \u{00B7}  \(clip.width)x\(clip.height)  \u{00B7}  \(clip.variable ? "up to " : "")\(framesPerSecond(clip.rate))"
    }
}

func framesPerSecond(_ rate: FrameRate) -> String {
    let value = rate.perSecond
    return value == value.rounded() ? "\(Int(value)) fps" : String(format: "%.2f fps", value)
}

struct Warning: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.padding)
            .background(Theme.warning)
    }
}
