import AppKit
import Engine
import Observation

enum ExportState: Equatable {
    case ready
    /// The sound levels are measured before the first frame is written.
    case measuring(Double)
    case running(Double)
    case stopped
    case done(URL, seconds: Double, bytes: Int)
    case failed(String)
}

/// What the export sheet shows and does: size, file name, folder, progress and cancel.
@MainActor @Observable
final class ExportModel: Identifiable {
    private let model: AppModel
    var name: String
    var folder: URL
    private(set) var state = ExportState.ready
    /// Counted up where the folders may have changed and the fields have not: a folder that
    /// was chosen, the end of an export, and Export itself.
    private var round = 0
    /// What the rule said, and to which question.
    @ObservationIgnored private var answered: (question: Question, reason: String?)?

    private struct Question: Equatable {
        let target: URL
        let film: Film
        let protected: [URL]
        let round: Int
    }
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The unfinished file of the running export, removed when the app quits during it.
    @ObservationIgnored private var partial: URL?
    @ObservationIgnored private var quitting: (any NSObjectProtocol)?
    /// The smoke run uses this to hold the export half way.
    @ObservationIgnored var atProgress: (@Sendable (Double) -> Void)?
    /// Another meter and a hold, for the smoke run's look at the measuring state.
    @ObservationIgnored var meter = SoundMeter.shared
    @ObservationIgnored var atMeasuring: (@Sendable (Double) -> Void)?
    /// Shorter for the smoke run's look at an export that stands still.
    @ObservationIgnored var stallLimit = exportStallLimit
    /// The engine's rule for a target, which lists every folder above it. The tests count it.
    @ObservationIgnored var rule: (URL, Film, [URL]) -> String? = { refusal(for: $0, of: $1, protecting: $2) }

    init(model: AppModel) {
        self.model = model
        name = model.folder.url?.lastPathComponent ?? "Film"
        folder = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        quitting = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if let partial = self?.partial { try? FileManager.default.removeItem(at: partial) }
            }
        }
    }

    var film: Film? { model.film }
    var size: FrameSize {
        get { model.film?.size ?? .new }
        set { model.setFilmSize(newValue) }
    }
    var running: Bool {
        switch state {
        case .running, .measuring: true
        default: false
        }
    }

    var target: URL {
        let typed = name.trimmingCharacters(in: .whitespaces)
        let named = typed.lowercased().hasSuffix(".mp4") ? String(typed.dropLast(4)) : typed
        return folder.appendingPathComponent(named + ".mp4")
    }

    /// Why Export is not possible as the fields stand.
    var refused: String? {
        let typed = name.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty || typed.hasPrefix(".") || typed.contains("/") { return "Give the film a file name." }
        guard let film else { return "The film has no clips." }
        if !model.missing.isEmpty { return "Find the missing clips before exporting." }
        if !model.lostRecordings.isEmpty { return "Find the missing recordings before exporting." }
        // The rule lists every folder above the target, too slow for each redraw. It is asked
        // when the question is new, before anything is answered, so that no answer to an
        // earlier question enables the button.
        let question = Question(target: target, film: film, protected: protected, round: round)
        if answered?.question != question { answered = (question, rule(target, film, protected)) }
        return answered?.reason
    }

    /// Said before an export: clips nobody has said anything about go out as recorded.
    var colourNote: String? {
        guard let film else { return nil }
        let unknown = film.clips.filter {
            film.colour.chosen[$0.url] == nil && model.gamma(of: $0.url)?.kind == .unknown
        }
        guard !unknown.isEmpty else { return nil }
        let names = unknown.map(\.name).joined(separator: ", ")
        return "Colour unknown, exported as recorded: \(names)."
    }

    var replaces: Bool { FileManager.default.fileExists(atPath: target.path) }

    private var protected: [URL] { model.folder.url.map { [$0] } ?? [] }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        panel.message = "Choose where the film is written."
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            state = .ready
            round += 1
        }
    }

    /// A field changed: the last result is no longer about these fields.
    func changed() { if !running { state = .ready } }

    func start() {
        guard !running else { return }
        // Nothing is written on a stored answer: the folders are looked at now (invariant I1).
        round += 1
        guard refused == nil, let film else {
            state = .ready
            return
        }
        let target = target, replace = replaces, protected = protected
        let partial = partialFile(for: target)
        self.partial = partial
        state = .running(0)
        let atProgress = atProgress, atMeasuring = atMeasuring, meter = meter, stallLimit = stallLimit
        let (states, report) = AsyncStream.makeStream(of: ExportState.self, bufferingPolicy: .bufferingNewest(1))
        task = Task {
            let showing = Task {
                for await next in states where running { state = next }
            }
            let start = ContinuousClock.now
            var result: ExportState
            do {
                try await export(film, to: target, protecting: protected, replace: replace, partial: partial,
                                 progress: {
                    report.yield(.running($0))
                    atProgress?($0)
                }, meter: meter, measuring: {
                    report.yield(.measuring($0))
                    atMeasuring?($0)
                }, stallLimit: stallLimit)
                let bytes = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                result = .done(target, seconds: (ContinuousClock.now - start) / .seconds(1), bytes: bytes)
            } catch is CancellationError {
                result = .stopped
            } catch {
                result = .failed(describe(error))
            }
            report.finish()
            await showing.value
            self.partial = nil
            state = result
            round += 1
        }
    }

    func cancel() { task?.cancel() }
}
