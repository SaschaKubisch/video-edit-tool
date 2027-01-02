import Foundation

/// Where the makers' LUTs are. Neither they nor anything made from them is part of the app:
/// they are read from where DaVinci Resolve installs them, and the ARRI cube is built in
/// memory when it is needed.
public struct LookFiles: Sendable {
    public var gen5: URL
    public var arriRec709: URL

    public init(gen5: URL, arriRec709: URL) {
        self.gen5 = gen5
        self.arriRec709 = arriRec709
    }

    /// `VE_LUT_ROOT` names another folder in place of Resolve's, for checks.
    public static var installed: LookFiles {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VE_LUT_ROOT"]
            ?? "/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT")
        return LookFiles(
            gen5: root.appendingPathComponent("Blackmagic Design/Blackmagic Gen 5 Film to Video.cube"),
            arriRec709: root.appendingPathComponent("Arri/Arri Alexa LogC to Rec709.dat"))
    }

    /// The LUTs a log clip of this film goes through, in order. A file that is missing or
    /// broken is an error with its name: a film is never shown without a look it should have.
    func cubes(for colour: FilmColour) throws -> [Cube] {
        var cubes: [Cube] = []
        switch colour.base {
        case .gen5:
            cubes.append(try Cubes.shared.read(gen5, as: "gen5", what: "The look Gen 5 Film to Video") {
                try Cube(cube: $0)
            })
        case .arri:
            cubes.append(try Cubes.shared.read(arriRec709, as: "arri", what: "The ARRI look") {
                ArriConversion.combined(with: try Cube(dat: $0))
            })
        }
        if let creative = colour.creative { cubes.append(try creativeCube(creative)) }
        return cubes
    }
}

/// A `.cube` file of the user's, read or refused with the reason.
public func creativeCube(_ file: URL) throws -> Cube {
    try Cubes.shared.read(file, as: "cube", what: "The LUT \(file.lastPathComponent)",
                          whenMissing: "Choose the file again or remove the LUT.") { try Cube(cube: $0) }
}

/// LUTs that were read, by file, so that a film of many clips reads each once. A changed file
/// is read again.
private final class Cubes: @unchecked Sendable {
    static let shared = Cubes()
    private let lock = NSLock()
    private var read: [String: Cube] = [:]

    func read(_ file: URL, as kind: String, what: String,
              whenMissing: String = "Install DaVinci Resolve, or choose another look.",
              _ make: (String) throws -> Cube) throws -> Cube {
        guard let values = try? file.resolvingSymlinksInPath()
            .resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]), let size = values.fileSize
        else {
            throw Failure("\(what) cannot be used: \(file.path) is missing. \(whenMissing)")
        }
        // A 65-point cube is 10 MB of text; far more is not a LUT.
        guard size < 100_000_000 else { throw Failure("\(what) cannot be used: \(file.path) is too large.") }
        let key = "\(kind) \(file.path) \(size) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        return try lock.withLock {
            if let cube = read[key] { return cube }
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                throw Failure("\(what) cannot be used: \(file.path) is not a text file, so it is no .cube LUT.")
            }
            do {
                let cube = try make(text)
                read[key] = cube
                return cube
            } catch {
                throw Failure("\(what) cannot be used: \(file.path): \(describe(error))")
            }
        }
    }
}
