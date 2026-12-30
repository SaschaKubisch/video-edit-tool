import AppKit
import Engine
import FilmDocuments
import Observation

enum FolderState: Equatable {
    case none
    case reading(URL, total: Int)
    case read(URL)
    case failed(URL, String)

    var url: URL? {
        switch self {
        case .none: nil
        case .reading(let url, _), .read(let url), .failed(let url, _): url
        }
    }
}

@MainActor @Observable
final class AppModel {
    private(set) var folder = FolderState.none
    private(set) var entries: [ClipEntry] = []
    var extensionProblem: BrawExtensionProblem?
    /// Something that was refused, shown above the list until the next folder.
    private(set) var notice: String?
    var selection: URL? {
        didSet {
            guard selection != oldValue else { return }
            if viewer.film != nil { keptPlayhead = viewer.frame }
            viewer.show(selected?.clip, sounds: sounds)
        }
    }
    /// The film on the timeline, nil until the first clip is added.
    private(set) var film: Film? { didSet { if film != oldValue { filmChanged() } } }
    /// Why the last clip was not added to the timeline.
    private(set) var timelineNotice: String?
    private var keptPlayhead = 0
    var chatVisible = true
    /// Set while the export sheet is open.
    var exporting: ExportModel?
    let viewer = Viewer()
    /// Where each area of the window is, for the smoke run's layout check.
    @ObservationIgnored var areas: [String: CGRect] = [:]
    @ObservationIgnored private var reading: Task<Void, Never>?
    /// The smoke run uses these: a pause after the first row, and a limit for real clips.
    @ObservationIgnored var afterFirstEntry: (@MainActor () async -> Void)?
    @ObservationIgnored var limit: Int?

    // The sound of the clips (AppModel+Sound.swift). Before the film's first clip it is
    // held here, after that by the film.
    private(set) var looseSounds = SoundBook()
    var sounds: SoundBook { film?.sounds ?? looseSounds }
    var recordings: [URL] = []
    /// What matching measured, pair by pair, for the run on real recordings.
    var compared: [Comparison] = []
    var matching = SoundMatchingState.none
    var measuring: Set<URL> = []
    var soundNotice: String?
    @ObservationIgnored var matchingTask: Task<Void, Never>?

    func editSound(_ edit: SoundEdit) throws {
        if film == nil {
            try looseSounds.apply(edit)
            document?.looseSounds = looseSounds
            // What matching found can be found again; what was set by hand would be lost.
            if case .matched = edit {} else { document?.updateChangeCount(.changeDone) }
        } else {
            try film?.apply(.sound(edit))
        }
        soundChanged()
    }

    /// The film's file (AppDocument.swift).
    @ObservationIgnored var document: FilmDocument?
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var loading = false
    var documentName = "Video Edit"
    var recentFilms: [URL] = []
    /// The clips of the film whose files are gone, and what the last search said.
    var missing: [MissingClip] = []
    var searchNotice: String?
    /// The recordings the film plays from whose files are gone.
    var lostRecordings: [MissingRecording] = []

    /// Shows the film of a document that was opened or newly made. That is no change to it.
    func load(_ film: Film?) {
        loading = true
        defer { loading = false }
        selection = nil
        viewer.show(nil)
        keptPlayhead = 0
        timelineNotice = nil
        missing = []
        searchNotice = nil
        // A matching that runs was for what was there before.
        matchingTask?.cancel()
        matching = .none
        soundNotice = nil
        looseSounds = film == nil ? document?.looseSounds ?? SoundBook() : SoundBook()
        self.film = film
        lostRecordings = film.map(missingRecordings(of:)) ?? []
        // A new film has no sound of its own yet: the open folder is matched for it.
        if film == nil, case .read(let folder) = folder { matchSound(in: folder) }
    }

    private func filmChanged() {
        lostRecordings = film.map(missingRecordings(of:)) ?? []
        document?.film = film
        if !loading { document?.updateChangeCount(.changeDone) }
    }

    /// The same clip in another place, by the engine's edit operation (invariant I3).
    func relink(_ missing: URL, to file: Clip) throws { try film?.apply(.relink(missing: missing, file: file)) }

    var selected: ClipEntry? { entries.first { $0.url == selection } }

    /// The film frame under the playhead.
    var playhead: Int { viewer.film != nil ? viewer.frame : keptPlayhead }

    var canAddToTimeline: Bool { selected?.clip != nil && viewer.state == .ready }

    func addToTimeline() {
        guard let clip = selected?.clip else { return }
        do {
            let first = film == nil
            var changed = try Film.adding(clip, to: film)
            if first {
                try changed.apply(.sounds(looseSounds))
                document?.looseSounds = SoundBook()
            }
            film = changed
            timelineNotice = nil
        } catch {
            timelineNotice = describe(error)
        }
    }

    /// The export sheet's size picker: the size is the film's, so the viewer follows it.
    func setFilmSize(_ size: FrameSize) {
        do {
            try film?.apply(.setSize(size))
        } catch {
            return timelineNotice = describe(error)
        }
        if let film, viewer.film != nil { viewer.show(film: film, at: viewer.frame) }
    }

    /// For the export check on real clips, which puts one second of several clips on the
    /// film: the timeline can only add whole clips.
    func useForCheck(_ film: Film?) { self.film = film }

    /// A click or a drag on the ruler: the viewer shows the film at that frame.
    func movePlayhead(to frame: Int) {
        guard let film, film.frameCount > 0 else { return }
        // Without the files there is no picture; the playhead still moves.
        guard missing.isEmpty, lostRecordings.isEmpty else { return keptPlayhead = frame }
        if viewer.film == film {
            viewer.seek(toFrame: frame)
        } else {
            selection = nil
            viewer.show(film: film, at: frame)
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder of recordings. Nothing in it is changed."
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    /// A drop on the window or a choice in the dialog.
    func open(_ url: URL) {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue {
            notice = "\(url.lastPathComponent) is a file. Drop a folder of recordings."
            return
        }
        reading?.cancel()
        matchingTask?.cancel()
        matching = .none
        recordings = []
        soundNotice = nil
        selection = nil
        entries = []
        extensionProblem = nil
        notice = nil
        folder = .reading(url, total: 0)
        let limit = limit
        reading = Task { [weak self] in
            guard let self else { return }
            do {
                let all = try await readFolder(url, limit: limit, onEntry: { entry, total in
                    await self.add(entry, total: total, of: url)
                })
                let problem = await detectBrawExtensionProblem(all)
                if Task.isCancelled { return }
                extensionProblem = problem
                folder = .read(url)
                matchSound(in: url)
            } catch {
                if Task.isCancelled { return }
                folder = .failed(url, describe(error))
            }
        }
    }

    private func add(_ entry: ClipEntry, total: Int, of url: URL) async {
        // A newer folder may have been opened while this one was still being read.
        guard !Task.isCancelled, folder.url == url else { return }
        entries.append(entry)
        folder = .reading(url, total: total)
        if entries.count == 1 { await afterFirstEntry?() }
    }
}
