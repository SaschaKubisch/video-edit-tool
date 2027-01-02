import AppKit
import Engine
import UniformTypeIdentifiers

/// The looks and the user's word on each clip. Every change is an edit of the engine
/// (invariant I3) and one step to undo.
extension AppModel {
    var colour: FilmColour { film?.colour ?? looseColour }

    /// What the clip's file says; nil until it was read.
    func gamma(of url: URL) -> Gamma? {
        entries.first { $0.url == url }?.gamma ?? gammas[url]
    }

    /// A film that was opened brings clips the open folder may not hold.
    func readGammas() {
        let unread = (film?.clips.map(\.url) ?? []).filter { gamma(of: $0) == nil }
        guard !unread.isEmpty else { return }
        Task {
            for url in unread {
                let read = await readGamma(url)
                // A file that is not there yet is asked again later.
                if FileManager.default.fileExists(atPath: url.path) { gammas[url] = read }
            }
        }
    }

    /// The clip the bar under the viewer is about.
    var colourSubject: Clip? {
        if let clip = selected?.clip { return clip }
        guard viewer.film != nil, let film else { return nil }
        return selectedSegment.flatMap { film.segment($0)?.clip } ?? film.placement(at: playhead)?.segment.clip
    }

    private func editColour(_ name: String, _ edit: ColourEdit) {
        guard window?.attachedSheet == nil else { return }
        colourNotice = nil
        do {
            try perform(name) { state in
                if state.film == nil {
                    try state.looseColour.apply(edit)
                } else {
                    try state.film?.apply(.colour(edit))
                }
            }
            colourChanged()
        } catch {
            colourNotice = describe(error)
        }
    }

    func setColour(_ use: ClipColour?, of clip: Clip) { editColour("Set Clip Colour", .clip(clip.url, use)) }

    func setBaseLook(_ look: BaseLook) { editColour("Change Look", .base(look)) }

    /// Read before it is taken: a LUT that cannot be used is refused with the reason.
    func setCreative(_ file: URL?) {
        do {
            if let file { _ = try creativeCube(file) }
            editColour(file == nil ? "Remove LUT" : "Add LUT", .creative(file))
        } catch {
            colourNotice = describe(error)
        }
    }

    func chooseCreative() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.prompt = "Choose"
        panel.message = "Choose a .cube LUT. It goes on camera log clips, after the film look. It is only read."
        if panel.runModal() == .OK, let url = panel.url { setCreative(url) }
    }

    /// The viewer is built again when the looks of a single clip it shows have changed; a film
    /// it shows is rebuilt with the edit.
    func colourChanged() {
        guard viewer.film == nil, let clip = selected?.clip, viewer.state != .empty, viewer.colour != colour
        else { return }
        viewer.show(clip, sounds: sounds, colour: colour, at: viewer.frame)
    }

    /// For the measurements on real clips: VE_LOOK names what the film is measured with:
    /// none, gen5 (the default) or arri.
    func useCheckLook(_ film: inout Film) throws {
        let environment = ProcessInfo.processInfo.environment
        switch environment["VE_LOOK"] {
        case "none":
            for clip in film.clips { try film.apply(.colour(.clip(clip.url, .asRecorded))) }
        case "arri": try film.apply(.colour(.base(.arri)))
        default: break
        }
        if let lut = environment["VE_LUT"] { try film.apply(.colour(.creative(URL(fileURLWithPath: lut)))) }
    }
}
