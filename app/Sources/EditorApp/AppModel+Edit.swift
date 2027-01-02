import AppKit
import Engine
import FilmDocuments

/// A clip of the timeline while the mouse drags it. The film changes when it is let go, so
/// that nothing is built while the mouse moves.
struct ClipDrag: Equatable {
    enum Kind: Equatable {
        case move
        case trim(ClipEdge)
    }

    let id: SegmentID
    let kind: Kind
    /// How far the mouse has gone, in frames.
    var moved = 0
    /// For a trim: what the clip gets when let go.
    var trim: Trim?
    /// For a move: the clip it goes before (nil: the end).
    var before: SegmentID?

    struct Trim: Equatable {
        var start: Int
        var count: Int
    }
}

/// Points per frame at the closest zoom.
private let closest = 12.0
/// How near, in points, an edge has to come to snap.
private let snapReach = 8.0

/// Editing the film by hand. Every change is an edit of the engine, and one step to undo.
extension AppModel {
    // MARK: - Steps

    /// One action of the user on the film (invariant I3 inside, FilmUndo.swift around).
    func perform(_ name: String, _ change: (inout FilmState) throws -> Void) rethrows {
        guard let document else { return }
        let old = film
        try document.perform(name, change)
        readDocument()
        filmEdited(from: old)
    }

    /// After a step, an undo or a redo: the window shows what the document holds.
    func readDocument() {
        guard let document else { return }
        if film != document.film { film = document.film }
        if film == nil {
            setLooseSounds(document.looseSounds)
            setLooseColour(document.looseColour)
        }
        readUndoTitles()
    }

    func readUndoTitles() {
        undoTitle = document?.undoManager?.undoMenuItemTitle ?? "Undo"
        redoTitle = document?.undoManager?.redoMenuItemTitle ?? "Redo"
    }

    func stepped() {
        let old = film
        readDocument()
        timelineNotice = nil
        filmEdited(from: old)
        soundChanged()
        colourChanged()
    }

    /// Undo for a text field that is being typed into, else for the film.
    func undo(redo: Bool = false) {
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(Selector((redo ? "redo:" : "undo:")), to: nil, from: nil)
        } else if window?.attachedSheet == nil {
            if redo { document?.undoManager?.redo() } else { document?.undoManager?.undo() }
        }
        readUndoTitles()
    }

    /// The viewer goes on from the picture it showed, and keeps playing.
    private func filmEdited(from old: Film?) {
        guard old?.segments != film?.segments || old?.size != film?.size || old?.colour != film?.colour
                || old?.levels != film?.levels
        else { return }
        drag = nil
        if let selectedSegment, film?.segment(selectedSegment) == nil { self.selectedSegment = nil }
        // A film that was emptied left the viewer with nothing; its return shows it again.
        let shown = viewer.film != nil || (old?.segments.isEmpty == true && selection == nil)
        let at = old.map { film?.frame(following: $0, at: playhead) ?? 0 } ?? 0
        keptPlayhead = at
        guard shown else { return }
        let playing = viewer.playing || resuming
        guard let film, !film.segments.isEmpty, missing.isEmpty, lostRecordings.isEmpty else {
            resuming = false
            return viewer.show(nil)
        }
        viewer.show(film: film, at: at)
        guard playing, at < film.frameCount - 1 else { return resuming = false }
        resuming = true
        Task {
            while viewer.state == .opening, viewer.film == film { try? await Task.sleep(for: .milliseconds(10)) }
            guard resuming, viewer.film == film else { return }
            resuming = false
            if viewer.state == .ready, !viewer.playing { viewer.togglePlay() }
        }
    }

    // MARK: - Actions of the window

    /// The viewer shows the film at the playhead, if it shows a clip of the list or nothing.
    func showFilm() {
        guard let film, !film.segments.isEmpty, viewer.film != film, missing.isEmpty, lostRecordings.isEmpty
        else { return }
        movePlayhead(to: min(playhead, film.frameCount - 1))
    }

    private var mayEdit: Bool { film?.segments.isEmpty == false && window?.attachedSheet == nil }

    private func edit(_ name: String, _ edit: FilmEdit) {
        guard mayEdit else { return }
        timelineNotice = nil
        do {
            try perform(name) { try $0.film?.apply(edit) }
        } catch {
            timelineNotice = describe(error)
        }
    }

    /// A click on a clip of the timeline, or on the space under the clips.
    func select(_ id: SegmentID?) {
        selectedSegment = id
        showFilm()
    }

    func splitAtPlayhead() {
        guard mayEdit, let film else { return }
        showFilm()
        let at = playhead
        guard let placed = film.placement(at: at), at > placed.start else {
            return timelineNotice = "Move the playhead inside a clip to split it."
        }
        edit("Split Clip", .split(placed.segment.id, at: at))
    }

    /// The selected clip, else the one under the playhead, loses what lies on one side of it.
    func trimToPlayhead(_ edge: ClipEdge) {
        guard mayEdit, let film else { return }
        showFilm()
        let at = playhead
        guard let placed = selectedSegment.flatMap({ film.placement($0) }) ?? film.placement(at: at),
              at > placed.start, at < placed.start + placed.segment.count else {
            return timelineNotice = "Move the playhead inside the clip to trim it there."
        }
        let before = at - placed.start, segment = placed.segment
        edit("Trim", edge == .start
             ? .trim(segment.id, start: segment.start + before, count: segment.count - before)
             : .trim(segment.id, start: segment.start, count: before))
    }

    /// How the picture of one clip of the timeline goes into the frame.
    func setFraming(_ framing: Framing, of id: SegmentID) {
        guard film?.segment(id)?.framing != framing else { return }
        showFilm()
        edit("Set Picture", .framing(id, framing))
    }

    /// The clip of the timeline the picture setting is about: the selected one, else the one
    /// on screen. None while the viewer shows a clip of the list.
    var framingSubject: Segment? {
        guard viewer.film != nil, let film else { return nil }
        return selectedSegment.flatMap { film.segment($0) } ?? film.placement(at: playhead)?.segment
    }

    // MARK: - Sound levels

    /// One value of the film's sound. Refused values say why and change nothing.
    func setLevels(_ change: (inout SoundLevels) -> Void) {
        guard mayEdit, let film else { return }
        var levels = film.levels
        change(&levels)
        levelsNotice = nil
        guard levels != film.levels else { return }
        do {
            try perform("Set Sound Levels") { try $0.film?.apply(.levels(levels)) }
        } catch {
            levelsNotice = describe(error)
        }
    }

    /// The crossfade of the cut before a clip of the timeline; nil for the film's.
    func setCrossfade(_ seconds: Double?, of id: SegmentID) {
        guard mayEdit, let segment = film?.segment(id) else { return }
        levelsNotice = nil
        guard segment.crossfade != seconds else { return }
        showFilm()
        do {
            try perform("Set Crossfade") { try $0.film?.apply(.crossfade(id, seconds)) }
        } catch {
            levelsNotice = describe(error)
        }
    }

    func deleteSelected() {
        guard let selectedSegment else { return }
        showFilm()
        edit("Delete Clip", .delete(selectedSegment))
    }

    /// One place earlier (-1) or later (1).
    func moveSelected(by step: Int) {
        guard let film, let id = selectedSegment,
              let index = film.segments.firstIndex(where: { $0.id == id }),
              film.segments.indices.contains(index + step) else { return }
        let before = step < 0 ? index + step : index + step + 1
        showFilm()
        edit("Move Clip", .move(id, before: film.segments.indices.contains(before) ? film.segments[before].id : nil))
    }

    // MARK: - Dragging

    /// The mouse is `points` from where it took the clip; `x` is where it is on the timeline.
    func dragClip(_ id: SegmentID, _ kind: ClipDrag.Kind, points: Double, x: Double) {
        guard mayEdit, let film else { return }
        if drag?.id != id {
            select(id)
            drag = ClipDrag(id: id, kind: kind)
        }
        guard var next = drag else { return }
        next.moved = Int((points / framePoints).rounded())
        switch next.kind {
        case .move:
            next.before = film.dropTarget(dragging: id, at: Int(x / framePoints))
        case .trim(let edge):
            let reach = max(1, Int(snapReach / framePoints))
            let targets = snapping ? film.snapTargets(dragging: id, playhead: playhead) : []
            next.trim = film.trimmed(id, edge, by: next.moved, snapTo: targets, within: reach)
                .map { ClipDrag.Trim(start: $0.start, count: $0.count) }
        }
        if next != drag { drag = next }
    }

    /// The mouse lets go: the whole drag is one step.
    func dropClip() {
        guard let drag, let film else { return }
        self.drag = nil
        switch drag.kind {
        case .move:
            guard drag.moved != 0 else { return }
            edit("Move Clip", .move(drag.id, before: drag.before))
        case .trim:
            guard let trim = drag.trim, let segment = film.segment(drag.id),
                  trim.start != segment.start || trim.count != segment.count else { return }
            edit("Trim", .trim(drag.id, start: trim.start, count: trim.count))
        }
    }

    // MARK: - Zoom

    private var fitPoints: Double {
        let frames = film?.frameCount ?? 0
        return frames > 0 && timelineWidth > 0 ? timelineWidth / Double(frames) : 1
    }

    /// Points on the timeline per frame of the film.
    var framePoints: Double { max(zoom ?? 0, fitPoints) }

    var canZoomIn: Bool { film?.segments.isEmpty == false && framePoints < max(closest, fitPoints) }
    var canZoomOut: Bool { zoom != nil && framePoints > fitPoints }

    func zoomIn() {
        guard canZoomIn else { return }
        zoom = min(framePoints * 2, closest)
    }

    func zoomOut() {
        let next = framePoints / 2
        zoom = next > fitPoints ? next : nil
    }

    func zoomToFit() { zoom = nil }
}
