import AVFoundation
import Accelerate

// Which recording belongs to which clip. A recording with the clip's own name stays with it.
// Otherwise the choice starts as in the Python tool's matcher.py: recording order is the natural
// order of the file names, pairs never cross, lengths decide, and where several lengths are close
// the sound decides. Whether a recording holds the clip's sound is then measured in pieces
// (Agreement.swift); where it does not, every recording is searched for one that does.

/// The measured offset of a recording against a clip, or why there is none. A failed
/// measurement is never an offset of 0.
public enum MeasuredOffset: Equatable, Sendable {
    /// Audio time minus video time.
    case seconds(Double)
    case failed(String)

    public var seconds: Double? { if case .seconds(let value) = self { value } else { nil } }
    public var reason: String? { if case .failed(let why) = self { why } else { nil } }
}

/// What matching found for a clip.
public struct SoundMatch: Equatable, Sendable {
    public let recording: URL
    public let measured: MeasuredOffset
    /// The share of the clip's pieces that find the offset in the recording, from 0 to 1; at
    /// most `unclearOffset` where that is not enough to be sure. A clip too short for two
    /// pieces has 1 where the offset of its whole sound stands out.
    public let certainty: Double

    /// An uncertain recording is played only after the user confirms it.
    public var isUncertain: Bool { certainty <= unclearOffset }

    public init(recording: URL, measured: MeasuredOffset, certainty: Double) {
        self.recording = recording
        self.measured = measured
        self.certainty = certainty
    }
}

public struct SoundMatching: Sendable {
    /// Every clip that was looked at; the value is nil when it has no recording.
    public let matches: [URL: SoundMatch?]
    /// Recordings that could not be read.
    public let unreadable: [URL]
    /// Every pair that was measured, for the report of a run on real recordings.
    public let compared: [Comparison]
}

/// What the pieces of a clip found in one recording.
public struct Comparison: Sendable {
    public let clip: URL
    public let recording: URL
    public let agreement: Agreement
    public let sure: Bool
}

private let recordingExtensions: Set<String> = ["wav", "flac", "aiff", "aif"]

/// The order of recording: runs of digits compare as numbers, case does not count.
func naturally(_ a: URL, _ b: URL) -> Bool {
    let x = a.lastPathComponent, y = b.lastPathComponent
    let order = x.compare(y, options: [.numeric, .caseInsensitive])
    return order == .orderedSame ? x < y : order == .orderedAscending
}

/// The recordings directly in the folder, in the order of recording. Hidden files are left out.
public func recordingFiles(in folder: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path)
        .filter { !$0.hasPrefix(".") && recordingExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        .map { folder.appendingPathComponent($0) }
        .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
        .sorted(by: naturally)
}

// MARK: - Pairing

/// The highest certainty of a match that is not sure.
public let unclearOffset = 0.25

/// Pieces that must agree, at the least, and the share of all pieces they must be.
private let leastAgreeing = 2
private let leastShare = 0.5
/// How much of a recording is searched.
private let searchedSeconds = 900.0
private let comparedSeconds = 60.0

/// Whether the recording holds the clip's sound. A clip that gives fewer than two pieces is
/// judged by whether the offset of its whole sound stands out.
func isSure(_ agreement: Agreement, clearPeak: Bool) -> Bool {
    guard agreement.pieces >= 2 else { return clearPeak }
    return agreement.agreeing >= leastAgreeing
        && Double(agreement.agreeing) >= leastShare * Double(agreement.pieces)
}

private let mostApart = 10.0
private let skipCost = 6.0
private let ambiguity = 5.0
private let soundWeight = 20.0 * ambiguity

/// How far apart the lengths are; pairs more than 10 s apart are not allowed.
func durationCost(videos: [Double], recordings: [Double]) -> [[Double]] {
    videos.map { video in
        recordings.map { abs(video - $0) > mostApart ? .infinity : abs(video - $0) }
    }
}

/// The cheapest pairing that keeps both lists in order. Leaving a file out costs
/// `skipPenalty`; a tie goes to pairing. Returns recording by video.
func alignInOrder(_ cost: [[Double]], skipPenalty: Double) -> [Int: Int] {
    let n = cost.count, m = cost.first?.count ?? 0
    guard n > 0, m > 0 else { return [:] }
    var total = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
    for i in 0...n { total[i][0] = skipPenalty * Double(i) }
    for j in 0...m { total[0][j] = skipPenalty * Double(j) }
    for i in 1...n {
        for j in 1...m {
            total[i][j] = min(total[i - 1][j - 1] + cost[i - 1][j - 1],
                              total[i - 1][j] + skipPenalty, total[i][j - 1] + skipPenalty)
        }
    }
    var pairs: [Int: Int] = [:]
    var i = n, j = m
    while i > 0, j > 0 {
        let paired = total[i - 1][j - 1] + cost[i - 1][j - 1]
        if paired.isFinite, paired <= total[i][j] + 1e-9 {
            pairs[i - 1] = j - 1
            i -= 1
            j -= 1
        } else if total[i - 1][j] + skipPenalty <= total[i][j] + 1e-9 {
            i -= 1
        } else {
            j -= 1
        }
    }
    return pairs
}

/// For every paired video, the recordings between those of its paired neighbours.
private func windows(_ pairs: [Int: Int], recordings: Int) -> [Int: Range<Int>] {
    let rows = pairs.keys.sorted()
    var found: [Int: Range<Int>] = [:]
    for (k, row) in rows.enumerated() {
        let low = k > 0 ? pairs[rows[k - 1]]! : -1
        let high = k + 1 < rows.count ? pairs[rows[k + 1]]! : recordings
        found[row] = low + 1..<high
    }
    return found
}

/// Videos with more than one recording of about the right length in their window.
func ambiguousCandidates(_ cost: [[Double]], _ pairs: [Int: Int]) -> [Int: [Int]] {
    var found: [Int: [Int]] = [:]
    for (row, window) in windows(pairs, recordings: cost.first?.count ?? 0) {
        let chosen = cost[row][pairs[row]!]
        let close = window.filter { cost[row][$0].isFinite && abs(cost[row][$0] - chosen) <= ambiguity }
        if close.count > 1 { found[row] = close }
    }
    return found
}

/// The pairing again, with what the sound says added to the cost.
func resolve(_ cost: [[Double]], scores: [Int: [Int: Double]]) -> [Int: Int] {
    var adjusted = cost
    for (row, byColumn) in scores {
        let best = byColumn.values.max() ?? 0
        for column in adjusted[row].indices {
            adjusted[row][column] += soundWeight * (max(best, 0) - (byColumn[column] ?? 0))
        }
    }
    return alignInOrder(adjusted, skipPenalty: skipCost)
}

// MARK: - Matching

private let noSound = MeasuredOffset.failed("The clip has no camera sound to compare with.")

/// The sound of a recording as it is compared.
private struct Take {
    let start: [Float]
    /// All that is searched, high-passed.
    let filtered: [Float]

    init(_ sound: [Float]) {
        start = Array(sound.prefix(Int(comparedSeconds * matchRate)))
        filtered = vDSP.doubleToFloat(highPassed(sound))
    }
}

private func take(of url: URL) async -> Take? {
    (try? await monoSound(of: url, seconds: searchedSeconds)).map(Take.init)
}

private struct Measurement {
    let offset: MeasuredOffset
    let agreement: Agreement
    let sure: Bool

    var certainty: Double {
        let share = agreement.pieces > 0 ? Double(agreement.agreeing) / Double(agreement.pieces) : 0
        if !sure { return min(share, unclearOffset) }
        return agreement.pieces >= 2 ? share : 1
    }
}

/// One clip against one recording. `byPeak` allows a clip too short for two pieces to be sure
/// by its whole sound: that is for the recording its name, length and order point to, not for a
/// search through all of them.
private func measure(camera: [Float]?, recording: Take?, byPeak: Bool = true) -> Measurement {
    func failed(_ why: MeasuredOffset) -> Measurement { Measurement(offset: why, agreement: .none, sure: false) }
    guard let camera else { return failed(noSound) }
    guard let recording else { return failed(.failed("The recording cannot be read.")) }
    let agreement = camera.isEmpty ? .none
        : pieceAgreement(camera: vDSP.doubleToFloat(highPassed(camera)), recording: recording.filtered)
    let peak = offsetPeak(camera: camera, recording: recording.start)
    let sure = isSure(agreement, clearPeak: byPeak && peak?.isClear == true)
    // The offset of the whole sounds, where the pieces do not point elsewhere: in a long
    // recording the clip may begin after the part that the whole sounds are compared in.
    if sure, agreement.pieces >= 2, let found = agreement.seconds,
       peak.map({ abs($0.seconds - found) > 0.05 }) ?? true {
        return Measurement(offset: .seconds(found), agreement: agreement, sure: true)
    }
    guard let peak else {
        return failed(.failed("No common sound was found: one of the two is silent or too short."))
    }
    return Measurement(offset: .seconds(peak.seconds), agreement: agreement, sure: sure)
}

/// Measures one clip against one recording, for a recording chosen by hand.
public func measureOffset(of clip: Clip, in recording: URL) async -> MeasuredOffset {
    let camera = try? await monoSound(of: clip.url)
    let sound = await take(of: recording)
    return measure(camera: camera, recording: sound).offset
}

/// Whether a recording carries the clip's own name.
private func named(_ recording: URL, for clip: Clip) -> Bool {
    recording.deletingPathExtension().lastPathComponent
        .compare(clip.url.deletingPathExtension().lastPathComponent, options: .caseInsensitive) == .orderedSame
}

/// Pairs the clips with the recordings and measures each pair. The files are only read.
/// `progress` gets the number of clips done and the number of clips.
public func matchSounds(
    _ clips: [Clip], with recordings: [URL], progress: (@Sendable (Int, Int) async -> Void)? = nil
) async throws -> SoundMatching {
    let clips = clips.sorted { naturally($0.url, $1.url) }
    var files: [URL] = [], lengths: [Double] = [], unreadable: [URL] = []
    for url in recordings.sorted(by: naturally) {
        try Task.checkCancellation()
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        if let length = try? await asset.load(.duration).seconds, length > 0 {
            files.append(url)
            lengths.append(length)
        } else {
            unreadable.append(url)
        }
    }

    var cameras: [Int: [Float]] = [:]
    func camera(_ row: Int) async -> [Float]? {
        if let found = cameras[row] { return found }
        let found = try? await monoSound(of: clips[row].url)
        cameras[row] = found
        return found
    }
    var takes: [Int: Take] = [:]
    func recording(_ column: Int) async -> Take? {
        if let found = takes[column] { return found }
        let found = await take(of: files[column])
        takes[column] = found
        return found
    }
    var compared: [Comparison] = []
    func compare(_ row: Int, _ column: Int, byPeak: Bool) async throws -> Measurement {
        try Task.checkCancellation()
        let found = measure(camera: await camera(row), recording: await recording(column), byPeak: byPeak)
        compared.append(Comparison(clip: clips[row].url, recording: files[column],
                                   agreement: found.agreement, sure: found.sure))
        return found
    }

    // A recording with the clip's own name stays with that clip.
    var own: [Int: Int] = [:]
    for (row, clip) in clips.enumerated() {
        let used = Set(own.values)
        own[row] = files.indices.first { !used.contains($0) && named(files[$0], for: clip) }
    }

    // The others by length and order.
    let rows = clips.indices.filter { own[$0] == nil }
    let columns = files.indices.filter { !own.values.contains($0) }
    let cost = durationCost(videos: rows.map { clips[$0].seconds }, recordings: columns.map { lengths[$0] })
    var pairs = alignInOrder(cost, skipPenalty: skipCost)
    var scores: [Int: [Int: Double]] = [:]
    for (row, close) in ambiguousCandidates(cost, pairs).sorted(by: { $0.key < $1.key }) {
        try Task.checkCancellation()
        guard let heard = await camera(rows[row]) else { continue }
        for column in close {
            guard let take = await recording(columns[column]) else { continue }
            scores[row, default: [:]][column] = similarity(heard, take.start)
        }
    }
    if !scores.isEmpty { pairs = resolve(cost, scores: scores) }
    let first = Dictionary(uniqueKeysWithValues: pairs.map { (rows[$0.key], columns[$0.value]) })

    var chosen: [Int: (column: Int, found: Measurement)] = [:]
    var done = 0
    func settled() async {
        done += 1
        await progress?(done, clips.count)
    }
    var open: [Int] = []
    for row in clips.indices {
        if let column = own[row] {
            chosen[row] = (column, try await compare(row, column, byPeak: true))
        } else if let column = first[row] {
            let found = try await compare(row, column, byPeak: true)
            if found.sure { chosen[row] = (column, found) }
        }
        if chosen[row] != nil { await settled() } else { open.append(row) }
    }

    // What is still open is searched for in every recording no clip is sure of.
    let taken = Set(own.values).union(chosen.values.map(\.column))
    var candidates: [(row: Int, column: Int, found: Measurement)] = []
    var tried: [Int: Measurement] = [:]
    for row in open {
        for column in files.indices where !taken.contains(column) {
            if first[row] == column {
                tried[row] = try await compare(row, column, byPeak: true)
            } else {
                let found = try await compare(row, column, byPeak: false)
                if found.sure { candidates.append((row, column, found)) }
            }
        }
        await settled()
    }
    // The best agreement first; each recording goes to one clip.
    candidates.sort {
        ($0.found.certainty, $0.found.agreement.agreeing, -$0.row) > ($1.found.certainty, $1.found.agreement.agreeing, -$1.row)
    }
    var given = taken
    for candidate in candidates where chosen[candidate.row] == nil && !given.contains(candidate.column) {
        chosen[candidate.row] = (candidate.column, candidate.found)
        given.insert(candidate.column)
    }
    // Where none holds the clip's sound, the choice by length and order stays, as uncertain.
    for row in open where chosen[row] == nil {
        guard let column = first[row], !given.contains(column), let found = tried[row] else { continue }
        chosen[row] = (column, found)
        given.insert(column)
    }

    var matches: [URL: SoundMatch?] = [:]
    for (row, clip) in clips.enumerated() {
        let match = chosen[row].map {
            SoundMatch(recording: files[$0.column], measured: $0.found.offset, certainty: $0.found.certainty)
        }
        matches.updateValue(match, forKey: clip.url)
    }
    return SoundMatching(matches: matches, unreadable: unreadable, compared: compared)
}
