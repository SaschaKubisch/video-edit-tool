import Engine
import SwiftUI

/// Wireframe option A: clip list, viewer, chat, and the timeline across the bottom.
struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ClipList(model: model).frame(width: Theme.listWidth).area("list", model)
                Line(vertical: true)
                ViewerPane(model: model).frame(maxWidth: .infinity).area("viewer", model)
                if model.chatVisible {
                    Line(vertical: true)
                    ChatPane().frame(width: Theme.chatWidth).area("chat", model)
                }
            }
            .frame(maxHeight: .infinity)
            Line(vertical: false)
            TimelinePane().frame(height: Theme.timelineHeight).area("timeline", model)
        }
        .frame(minWidth: 1000, minHeight: 560)
        .background(Theme.window)
        .foregroundStyle(Theme.text)
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .navigationTitle(model.folder.url?.lastPathComponent ?? "Video Edit")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Open Folder") { model.chooseFolder() }
                if model.film?.segments.isEmpty == false {
                    Button("Export") { model.exporting = ExportModel(model: model) }
                }
                Button {
                    model.chatVisible.toggle()
                } label: {
                    Label(model.chatVisible ? "Hide Chat" : "Show Chat", systemImage: "sidebar.right")
                }
                .help(model.chatVisible ? "Hide the chat area" : "Show the chat area")
            }
        }
        .sheet(item: $model.exporting) { export in
            ExportSheet(export: export) { model.exporting = nil }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
    }

    private var subtitle: String {
        guard !model.entries.isEmpty else { return "" }
        let unreadable = model.entries.filter { $0.clip == nil }.count
        let clips = "\(model.entries.count) \(model.entries.count == 1 ? "file" : "files")"
        return unreadable == 0 ? clips : "\(clips), \(unreadable) cannot be opened"
    }
}

extension View {
    /// Notes where an area of the window is.
    func area(_ name: String, _ model: AppModel) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.areas[name] = $0 }
            .onDisappear { model.areas[name] = nil }
    }
}

struct Line: View {
    let vertical: Bool
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct PaneHeader: View {
    let title: String
    var detail = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(detail).font(.system(size: 11)).foregroundStyle(Theme.secondary).monospacedDigit()
            }
            .padding(.horizontal, Theme.padding)
            .frame(height: 30)
            Line(vertical: false)
        }
    }
}

/// A sentence in the middle of an empty area.
struct Empty: View {
    let text: String
    var colour = Theme.secondary

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(colour)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
            .padding(Theme.padding * 2)
    }
}

struct ChatPane: View {
    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "Chat")
            Spacer()
        }
        .background(Theme.panel)
    }
}

struct TimelinePane: View {
    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "Timeline")
            Empty(text: "The film has no clips yet.")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.panel)
    }
}
