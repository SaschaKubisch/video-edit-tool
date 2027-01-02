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
            viewer.show(selected?.clip, sounds: sounds, colour: colour)
        }
    }
    /// The film on the timeline, nil until the first clip is added.
    var film: Film? { didSet { if film != oldValue { filmChanged() } } }
    /// Why the last clip was not added to the timeline, or the last edit not made.
    var timelineNotice: String?
    var keptPlayhead = 0
    // Editing by hand (AppModel+Edit.swift).
    var selectedSegment: SegmentID?
    var drag: ClipDrag?
    var snapping = true
    /// Points per frame when the timeline is zoomed in, nil when the whole film fits.
    var zoom: Double?
    var timelineWidth = 0.0
    var undoTitle = "Undo"
    var redoTitle = "Redo"
    /// The viewer played when an edit rebuilt it, and goes on when it is ready.
    @ObservationIgnored var resuming = false
    var chatVisible = true
    /// The sound levels under the viewer are opened, and why a typed value was not taken.
    var levelsShown = false
    var levelsNotice: String?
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

    func setLooseSounds(_ book: SoundBook) { looseSounds = book }

    // Colour (AppModel+Colour.swift), held like the sound before the film's first clip.
    private(set) var looseColour = FilmColour()
    /// What the files of clips outside the open folder say.
    var gammas: [URL: Gamma] = [:]
    var colourNotice: String?

    func setLooseColour(_ colour: FilmColour) { looseColour = colour }

    /// What matching found and found files are no step to undo; what is set by hand is one.
    func editSound(_ edit: SoundEdit) throws {
        func apply(_ state: inout FilmState) throws {
            if state.film == nil {
                try state.loose.apply(edit)
            } else {
                try state.film?.apply(.sound(edit))
            }
        }
        switch edit {
        case .matched:
            try document?.note(unsaved: film != nil, apply)
            readDocument()
        case .relink(let missing, let file):
            try document?.found(.recording(missing: missing, file: file))
            readDocument()
        case .choose: try perform("Choose Recording", apply)
        case .type: try perform("Set Offset", apply)
        case .confirm: try perform("Confirm Recording", apply)
        case .backToMatch: try perform("Use the Match", apply)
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
    var missing: [MissingClip] {
        // A clip that was taken off the timeline is not asked for while it is off.
        get { gone.filter { clip in film?.clips.contains { $0.url == clip.id } == true } }
        set { gone = newValue }
    }
    private(set) var gone: [MissingClip] = []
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
        levelsNotice = nil
        selectedSegment = nil
        drag = nil
        zoom = nil
        resuming = false
        missing = []
        searchNotice = nil
        // A matching that runs was for what was there before.
        matchingTask?.cancel()
        matching = .none
        soundNotice = nil
        looseSounds = film == nil ? document?.looseSounds ?? SoundBook() : SoundBook()
        looseColour = film == nil ? document?.looseColour ?? FilmColour() : FilmColour()
        colourNotice = nil
        self.film = film
        readUndoTitles()
        lostRecordings = film.map(missingRecordings(of:)) ?? []
        // A new film has no sound of its own yet: the open folder is matched for it.
        if film == nil, case .read(let folder) = folder { matchSound(in: folder) }
    }

    private func filmChanged() {
        lostRecordings = film.map(missingRecordings(of:)) ?? []
        // Steps and facts go to the document first (FilmUndo.swift); this is for the film
        // of the export check.
        if !loading { document?.film = film }
        readGammas()
    }

    /// The same clip in another place, by the engine's edit operation (invariant I3).
    func relink(_ missing: URL, to file: Clip) throws {
        try document?.found(.clip(missing: missing, file: file))
        readDocument()
    }

    var selected: ClipEntry? { entries.first { $0.url == selection } }

    /// The film frame under the playhead.
    var playhead: Int { viewer.film != nil ? viewer.frame : keptPlayhead }

    var canAddToTimeline: Bool { selected?.clip != nil && viewer.state == .ready }

    func addToTimeline() {
        guard let clip = selected?.clip else { return }
        do {
            try perform("Add Clip") { state in
                var changed = try Film.adding(clip, to: state.film)
                if state.film == nil {
                    try changed.apply(.sounds(state.loose))
                    state.loose = SoundBook()
                    try changed.apply(.colours(state.looseColour))
                    state.looseColour = FilmColour()
                }
                state.film = changed
            }
            timelineNotice = nil
        } catch {
            timelineNotice = describe(error)
        }
    }

    /// The export sheet's size picker: the size is the film's, so the viewer follows it.
    func setFilmSize(_ size: FrameSize) {
        do {
            try perform("Change Size") { try $0.film?.apply(.setSize(size)) }
        } catch {
            timelineNotice = describe(error)
        }
    }

    /// For the export check on real clips, which puts one second of several clips on the
    /// film at once.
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
