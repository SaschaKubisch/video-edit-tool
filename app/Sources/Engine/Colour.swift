import Foundation

/// The base look the film gives its log clips.
public enum BaseLook: String, CaseIterable, Sendable {
    /// Blackmagic's "Gen 5 Film to Video".
    case gen5
    /// Gen 5 Film turned into ARRI LogC, then ARRI's Rec.709 look.
    case arri

    public var name: String {
        switch self {
        case .gen5: "Gen 5 Film to Video"
        case .arri: "ARRI"
        }
    }
}

/// The user's word on a clip, over what its file says.
public enum ClipColour: String, Sendable {
    /// Camera log: it gets the film's look.
    case log
    /// It is shown as it was recorded.
    case asRecorded
}

/// What the user chose about colour: one base look and at most one creative LUT for the film,
/// and per clip whether it is log. Both looks go on log clips only.
public struct FilmColour: Equatable, Sendable {
    public private(set) var base = BaseLook.gen5
    /// A `.cube` file of the user's, applied after the base look.
    public private(set) var creative: URL?
    /// By the clip's file. A clip that is not here follows its file.
    public private(set) var chosen: [URL: ClipColour] = [:]

    public init() {}

    /// Whether the clip gets the looks, given what its file says.
    public func looks(for clip: URL, gamma: Gamma.Kind) -> Bool {
        switch chosen[clip] {
        case .log: true
        case .asRecorded: false
        case nil: gamma == .log
        }
    }

    public mutating func apply(_ edit: ColourEdit) throws {
        switch edit {
        case .clip(let clip, let colour): chosen[clip] = colour
        case .base(let look): base = look
        case .creative(let file): creative = file
        }
    }

    mutating func moveClip(_ old: URL, to new: URL) {
        guard old != new, let colour = chosen.removeValue(forKey: old) else { return }
        chosen[new] = colour
    }
}

public enum ColourEdit: Sendable {
    /// nil: as the clip's file says.
    case clip(URL, ClipColour?)
    case base(BaseLook)
    case creative(URL?)
}
