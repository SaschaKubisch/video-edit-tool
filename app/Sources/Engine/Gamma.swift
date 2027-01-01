import AVFoundation

/// Whether a clip's picture arrives as camera log. Read from the file, never guessed from the
/// picture or from the file's extension.
public struct Gamma: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// Camera log: it gets the film's look.
        case log
        /// Already normal video: it gets none.
        case converted
        /// The file does not say. The user is asked.
        case unknown
    }

    public let kind: Kind
    /// What the file says, in words, for the window.
    public let note: String

    public init(_ kind: Kind, _ note: String) {
        self.kind = kind
        self.note = note
    }

    /// The decision, from what was read. `format` is the video's format description (the
    /// media extension adds `LUTInitialMode` to it for Blackmagic RAW), `metadata` the
    /// movie's own key and value pairs, `sidecar` the text of the `.sidecar` file beside the
    /// clip, which the decoder lets override the clip's settings (checked on Blackmagic's
    /// sample and a copy of a camera clip).
    static func decide(raw: Bool, transfer: String?, lutMode: String?, metadata: [String: String],
                       sidecar: String?) -> Gamma {
        func setting(_ key: String) -> String? {
            sidecar.flatMap { sidecarValue(key, in: $0) } ?? metadata[key]
        }
        let camera = raw || metadata["viewing_gamma"] != nil
        guard camera else {
            // A Blackmagic camera's other formats are tagged Rec.709 also when they hold log.
            if metadata["manufacturer"]?.contains("Blackmagic") == true {
                return Gamma(.unknown, "a Blackmagic camera file that names no gamma")
            }
            switch transfer {
            case "ITU_R_709_2", "IEC_sRGB", "SMPTE_240M_1995": return Gamma(.converted, "normal video")
            case nil: return Gamma(.unknown, "the video names no gamma")
            case let other?: return Gamma(.unknown, "transfer function \(other)")
            }
        }
        switch lutMode ?? setting("post_3dlut_mode") {
        case nil, "Disabled": break
        // The decoder applies that LUT, so the picture is not log any more.
        case "Embedded", "Sidecar": return Gamma(.converted, "the clip's own 3D LUT is applied")
        case let other?: return Gamma(.unknown, "3D LUT mode \(other)")
        }
        switch setting("viewing_gamma") {
        case "Blackmagic Design Film":
            // The looks are made for generation 5; other generations encode log differently.
            guard let generation = setting("viewing_bmdgen"), generation == "5" else {
                return Gamma(.unknown, "Blackmagic Film, but not colour science generation 5")
            }
            return Gamma(.log, "Blackmagic Design Film")
        case let name? where ["Blackmagic Design Video", "Blackmagic Design Extended Video", "Rec.709"].contains(name):
            return Gamma(.converted, name)
        case let name?:
            return Gamma(.unknown, "gamma \(name)")
        case nil:
            return Gamma(.unknown, "the clip names no gamma")
        }
    }
}

/// One value of a `.sidecar` file. Not read as JSON: its LUT strings hold raw line breaks,
/// which a JSON reader refuses.
func sidecarValue(_ key: String, in text: String) -> String? {
    let pattern = "\"\(NSRegularExpression.escapedPattern(for: key))\"\\s*:\\s*(\"([^\"]*)\"|[0-9]+)"
    guard let match = try? NSRegularExpression(pattern: pattern)
        .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
        let whole = Range(match.range(at: 1), in: text) else { return nil }
    return Range(match.range(at: 2), in: text).map { String(text[$0]) } ?? String(text[whole])
}

/// The gamma of the clip at `url`. Only reads. What cannot be read gives `unknown`.
public func readGamma(_ url: URL) async -> Gamma {
    let read = try? await openingTwiceIfTurnedAway(url.lastPathComponent) {
        try await gamma(of: AVURLAsset(url: url))
    }
    return read ?? Gamma(.unknown, "the file cannot be read")
}

/// The same for a file that is open. Throws when it cannot be read: the composition must not
/// take a failed read for a clip without a look.
func gamma(of asset: AVURLAsset) async throws -> Gamma {
    let url = asset.url
    guard let track = try await asset.loadTracks(withMediaType: .video).first,
          let format = try await track.load(.formatDescriptions).first
    else { throw Failure("\(url.lastPathComponent) has no video.") }
    let extensions = (CMFormatDescriptionGetExtensions(format) as? [String: Any]) ?? [:]
    let code = format.mediaSubType.rawValue
    // Blackmagic RAW is decoded to pictures tagged Rec.709 whatever they hold.
    let raw = extensions["LUTInitialMode"] != nil || extensions["ClipInfo"] != nil
        || code >> 16 == 0x6272  // "br..", the codes of Blackmagic RAW
        || code == 0x42524157    // "BRAW"
    let beside = url.deletingPathExtension().appendingPathExtension("sidecar")
    var sidecar: String?
    if raw, FileManager.default.fileExists(atPath: beside.path) {
        guard let text = try? String(contentsOf: beside, encoding: .utf8) else {
            return Gamma(.unknown, "the clip's .sidecar file cannot be read")
        }
        sidecar = text
    }
    return Gamma.decide(
        raw: raw, transfer: extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
        lutMode: extensions["LUTInitialMode"] as? String, metadata: movieMetadata(url), sidecar: sidecar)
}

/// The `mdta` keys and values of the movie (`moov/meta`). AVFoundation gives only some of a
/// `.braw` clip's; the gamma is not among them. Numbers are written out in words.
func movieMetadata(_ url: URL) -> [String: String] {
    guard let file = try? FileHandle(forReadingFrom: url) else { return [:] }
    defer { try? file.close() }

    func number(_ data: Data, _ at: Int, _ count: Int) -> Int {
        data.dropFirst(at).prefix(count).reduce(0) { $0 << 8 | Int($1) }
    }
    /// The atoms in `data`: four characters and what they hold.
    func atoms(_ data: Data) -> [(String, Data)] {
        var found: [(String, Data)] = [], at = 0
        while at + 8 <= data.count {
            var size = number(data, at, 4), head = 8
            let type = String(decoding: data.dropFirst(at + 4).prefix(4), as: UTF8.self)
            if size == 1, at + 16 <= data.count { size = number(data, at + 8, 8); head = 16 }
            if size == 0 { size = data.count - at }
            guard size >= head, size <= data.count - at else { break }
            found.append((type, Data(data.dropFirst(at + head).prefix(size - head))))
            at += size
        }
        return found
    }

    var offset: UInt64 = 0
    var movie: Data?
    // The movie atom of a camera file comes after gigabytes of frames: skip by the sizes.
    for _ in 0..<64 {
        guard (try? file.seek(toOffset: offset)) != nil, let header = try? file.read(upToCount: 16), header.count >= 8
        else { break }
        var size = UInt64(number(header, 0, 4)), head: UInt64 = 8
        if size == 1, header.count == 16 { size = UInt64(number(header, 8, 8)); head = 16 }
        if String(decoding: header.dropFirst(4).prefix(4), as: UTF8.self) == "moov" {
            // A movie atom is some hundred kilobytes; more than this is not one.
            guard size > head, size - head < 64 << 20, (try? file.seek(toOffset: offset + head)) != nil else { break }
            movie = try? file.read(upToCount: Int(size - head))
            break
        }
        guard size >= head, offset <= UInt64.max - size else { break }
        offset += size
    }
    guard let movie, var meta = atoms(movie).first(where: { $0.0 == "meta" })?.1 else { return [:] }
    // A QuickTime meta atom holds atoms at once, an ISO one has four bytes before them.
    if meta.starts(with: [0, 0, 0, 0]) { meta = Data(meta.dropFirst(4)) }
    let parts = atoms(meta)
    guard let table = parts.first(where: { $0.0 == "keys" })?.1, table.count > 8,
          let list = parts.first(where: { $0.0 == "ilst" })?.1 else { return [:] }
    // Each entry of the key table is shaped like an atom: size, "mdta", name.
    var keys: [String] = [], at = 8
    while at + 8 <= table.count {
        let size = number(table, at, 4)
        guard size >= 8, size <= table.count - at else { break }
        keys.append(String(decoding: table.dropFirst(at + 8).prefix(size - 8), as: UTF8.self))
        at += size
    }
    var result: [String: String] = [:]
    var index = 0
    while index + 8 <= list.count {
        // The type of an item is the number of its key, counted from 1.
        let size = number(list, index, 4), key = number(list, index + 4, 4)
        guard size >= 8, size <= list.count - index else { break }
        if key >= 1, key <= keys.count,
           let value = atoms(Data(list.dropFirst(index + 8).prefix(size - 8))).first(where: { $0.0 == "data" })?.1,
           value.count >= 8 {
            let type = number(value, 0, 4), body = Data(value.dropFirst(8))
            if type == 1 {
                result[keys[key - 1]] = String(decoding: body, as: UTF8.self)
            } else if [21, 22, 65, 66, 67, 75, 76, 77, 78].contains(type), body.count <= 8 {
                result[keys[key - 1]] = String(number(body, 0, body.count))
            }
        }
        index += size
    }
    return result
}
