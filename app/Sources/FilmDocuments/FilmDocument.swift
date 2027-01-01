import AppKit
import Engine

/// The film as a Mac document: save, save as, autosave and versions come from NSDocument.
/// What this class adds is the file's format (the engine's) and one rule: nothing is written
/// into a folder that holds originals (invariant I1). Every way NSDocument writes or moves
/// the file is checked here.
@objc(FilmDocument)
public final class FilmDocument: NSDocument {
    public nonisolated static let type = "local.video-edit.film"
    public nonisolated static let fileExtension = "videoedit"

    public var film: Film?
    /// The sound set before the film's first clip; after that the film holds it.
    public var looseSounds = SoundBook()
    /// The colour choices made before the film's first clip.
    public var looseColour = FilmColour()
    /// Folders that hold originals besides those the rule finds: the app gives the open one.
    public var protected: () -> [URL] = { [] }
    /// The window asks for these; the app gives them.
    public static var makeWindows: ((FilmDocument) -> Void)?
    public var reverted: () -> Void = {}
    public var renamed: () -> Void = {}
    /// An undo or redo changed `film` or `looseSounds` (FilmUndo.swift).
    public var stepped: (() -> Void)?
    /// The files found in other places since the film was read.
    var moves: [FileMove] = []
    /// The steps to undo and redo (FilmUndo.swift). NSDocument does not watch this manager:
    /// it counted its changes a turn of the run loop late, or not at all, and a film was
    /// then not autosaved. The changes are counted by hand, as before there was undo.
    private let steps = UndoManager()
    public override var undoManager: UndoManager? {
        get { steps }
        set {}
    }

    public override init() {
        super.init()
        hasUndoManager = false
    }

    public nonisolated override class var autosavesInPlace: Bool { true }

    public nonisolated override var fileURL: URL? {
        didSet {
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.renamed() } }
        }
    }

    public nonisolated override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] { [Self.type] }
    public nonisolated override class var readableTypes: [String] { [type] }
    public nonisolated override class func isNativeType(_ type: String) -> Bool { type == Self.type }
    public nonisolated override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType)
        -> String? { Self.fileExtension }

    // NSDocument reads and writes on the main thread unless asked otherwise, which this
    // class does not ask for.
    public nonisolated override func data(ofType typeName: String) throws -> Data {
        try MainActor.assumeIsolated { try FilmFile.data(for: film, loose: looseSounds, looseColour: looseColour) }
    }

    public nonisolated override func read(from data: Data, ofType typeName: String) throws {
        let read: (film: Film?, loose: SoundBook, colour: FilmColour)
        do {
            read = (try FilmFile.film(from: data), try FilmFile.looseSounds(from: data),
                    try FilmFile.looseColour(from: data))
        } catch {
            // AppKit words its own alert; the reason is what it keeps of ours.
            throw NSError(domain: "local.video-edit", code: 2, userInfo: [
                NSLocalizedDescriptionKey: describe(error), NSLocalizedFailureReasonErrorKey: describe(error),
            ])
        }
        MainActor.assumeIsolated {
            film = read.film
            looseSounds = read.loose
            looseColour = read.colour
        }
    }

    private var answer: ((Bool) -> Void)?

    /// What closing a window does on a Mac: a saved film is saved by itself, one that was
    /// never saved is asked about. `then` gets false when the person cancels.
    public func confirmClose(_ then: @escaping (Bool) -> Void) {
        answer = then
        canClose(withDelegate: self, shouldClose: #selector(answered(_:shouldClose:contextInfo:)), contextInfo: nil)
    }

    @objc private func answered(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let then = answer
        answer = nil
        then?(shouldClose)
    }

    /// "Duplicate", from the menu and from AppKit's own questions. After AppKit's copy, asking
    /// the copy to close, to give the window to another film, waited for ever (seen in the
    /// smoke run). So the steps AppKit takes around `duplicate()` are left out.
    public override func duplicate(withDelegate delegate: Any?, didDuplicate didDuplicateSelector: Selector?,
                                   contextInfo: UnsafeMutableRawPointer?) {
        var made = false
        do {
            _ = try duplicate()
            made = true
        } catch {
            presentError(error)
        }
        guard let delegate = delegate as? NSObject, let selector = didDuplicateSelector else { return }
        typealias Told = @convention(c) (NSObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(delegate.method(for: selector), to: Told.self)(delegate, selector, self, made, contextInfo)
    }

    public override func duplicate() throws -> NSDocument {
        let copy = FilmDocument()
        copy.fileType = Self.type
        copy.film = film
        copy.looseSounds = looseSounds
        copy.looseColour = looseColour
        copy.displayName = "\(displayName ?? "Untitled") copy"
        NSDocumentController.shared.addDocument(copy)
        copy.makeWindowControllers()
        copy.updateChangeCount(.changeDone)
        return copy
    }

    /// No clips and no file: nothing in it that could be lost.
    public var isBlank: Bool { film == nil && fileURL == nil && !looseSounds.hasHandSettings
        && looseColour == FilmColour() }

    public override func makeWindowControllers() {
        Self.makeWindows?(self)
    }

    /// Why the film may not be written to `url`, or nil when it may. A link is followed: the
    /// folder it is in and the folder it leads into both count.
    public func refusal(for url: URL) -> String? {
        // The folders of the clips and of the recordings.
        let clips = (film?.clips.map(\.url) ?? []) + (film?.sounds.referenced ?? []) + looseSounds.referenced
        let protected = protected()
        return originalsRefusal(for: url, clips: clips, protecting: protected)
            ?? originalsRefusal(for: url.resolvingSymlinksInPath(), clips: clips, protecting: protected)
    }

    private func check(_ url: URL, _ what: String = "The film was not saved.") throws {
        guard let reason = refusal(for: url) else { return }
        throw NSError(domain: "local.video-edit", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "\(what) \(reason)",
            NSLocalizedFailureReasonErrorKey: reason,
        ])
    }

    public override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                              completionHandler: @escaping ((any Error)?) -> Void) {
        // Before NSDocument does anything, such as keeping a version.
        do {
            try check(url)
        } catch {
            return completionHandler(error)
        }
        super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
    }

    public nonisolated override func writeSafely(to url: URL, ofType typeName: String,
                                     for saveOperation: NSDocument.SaveOperationType) throws {
        try MainActor.assumeIsolated { try check(url) }
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
    }

    /// NSDocument asks this before it saves over the file by itself. For a film whose folder
    /// has received originals it then offers to duplicate instead.
    public override func checkAutosavingSafety() throws {
        if let fileURL { try check(fileURL, "The film cannot be saved here any more.") }
        try super.checkAutosavingSafety()
    }

    /// "Move To" and renaming in the title bar.
    public override func move(to url: URL, completionHandler: (((any Error)?) -> Void)? = nil) {
        do {
            try check(url, "The film was not moved.")
            if let fileURL { try check(fileURL, "The film was not moved.") }
        } catch {
            completionHandler?(error)
            return
        }
        super.move(to: url, completionHandler: completionHandler)
    }

    public override func lock(completionHandler: (((any Error)?) -> Void)? = nil) {
        do {
            if let fileURL { try check(fileURL, "The film was not locked.") }
        } catch {
            completionHandler?(error)
            return
        }
        super.lock(completionHandler: completionHandler)
    }

    public override func unlock(completionHandler: (((any Error)?) -> Void)? = nil) {
        do {
            if let fileURL { try check(fileURL, "The film was not unlocked.") }
        } catch {
            completionHandler?(error)
            return
        }
        super.unlock(completionHandler: completionHandler)
    }

    public override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        forgetSteps()
        reverted()
    }
}
