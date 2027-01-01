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
    /// pieces has 1 where the offset of its whole sound stands out. What is enough is in
    /// Agreement.swift.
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
    /// The most recordings that were held whole at one time.
    let recordingsHeld: Int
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

/// How much of a recording is searched, and how much of it is read where the clip is expected
/// near its start: the 60 s the whole sounds are compared in, and a minute more for pieces.
private let searchedSeconds = 900.0
private let comparedSeconds = 60.0
private let nearSeconds = 125.0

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

private func filtered(_ sound: [Float]) -> [Float] {
    sound.isEmpty ? [] : vDSP.doubleToFloat(highPassed(sound))
}

/// The sound of a clip as it is compared.
private struct Camera: Sendable {
    let sound: [Float]
    /// High-passed, and that at half the rate for the search.
    let pieces: [Float], search: [Float]

    init(_ sound: [Float]) {
        self.sound = sound
        pieces = filtered(sound)
        search = halved(pieces)
    }
}

/// All that is searched of a recording, high-passed, and that at half the rate.
private final class Whole: Sendable {
    let pieces: [Float]
    let search: Searched

    init(pieces: [Float], search: Searched) {
        self.pieces = pieces
        self.search = search
    }
}

/// Counts the recordings that are still held whole.
private struct Held {
    private struct Entry { weak var whole: Whole? }
    private var entries: [Entry] = []
    private(set) var most = 0

    mutating func add(_ whole: Whole?) {
        guard let whole else { return }
        if !entries.contains(where: { $0.whole === whole }) { entries.append(Entry(whole: whole)) }
        most = max(most, entries.count { $0.whole != nil })
    }
}

private func search(_ camera: Camera, _ all: Whole) -> Agreement {
    pieceAgreement(camera: camera.pieces, recording: all.pieces,
                   places: fittingPlaces(camera: camera.search, recording: all.search))
}

/// The sound of a recording as it is compared. All of it is read only when it is searched.
private final class Take {
    let url: URL
    let start: [Float]
    let near: [Float]
    private(set) var whole: Whole?

    init?(_ url: URL) async {
        guard let sound = try? await monoSound(of: url, seconds: nearSeconds) else { return nil }
        self.url = url
        start = Array(sound.prefix(Int(comparedSeconds * matchRate)))
        near = filtered(sound)
    }

    func everything() async -> Whole {
        if let whole { return whole }
        // Nothing more to read where all of it is already there.
        var pieces = near
        if Double(near.count) >= (nearSeconds - 1) * matchRate,
           let sound = try? await monoSound(of: url, seconds: searchedSeconds) {
            pieces = filtered(sound)
        }
        let found = Whole(pieces: pieces, search: Searched(halved(pieces)))
        whole = found
        return found
    }
}

private struct Measurement {
    let offset: MeasuredOffset
    let agreement: Agreement
    let sure: Bool

    var certainty: Double {
        if !sure { return min(agreement.share, unclearOffset) }
        return agreement.pieces >= 2 ? agreement.share : 1
    }
}

private let noCommonSound = MeasuredOffset.failed("No common sound was found: one of the two is silent or too short.")
private let unreadableRecording = MeasuredOffset.failed("The recording cannot be read.")

private func failed(_ why: MeasuredOffset) -> Measurement { Measurement(offset: why, agreement: .none, sure: false) }

/// The offset of the whole sounds, where the pieces do not point elsewhere: in a long
/// recording the clip may begin after the part that the whole sounds are compared in.
private func measurement(peak: FoundOffset?, _ agreement: Agreement, sure: Bool) -> Measurement {
    if sure, agreement.pieces >= 2, let found = agreement.seconds,
       peak.map({ abs($0.seconds - found) > 0.05 }) ?? true {
        return Measurement(offset: .seconds(found), agreement: agreement, sure: true)
    }
    guard let peak else { return failed(noCommonSound) }
    return Measurement(offset: .seconds(peak.seconds), agreement: agreement, sure: sure)
}

/// A clip against the recording that its name, or its length and order, point to. There two
/// pieces can be enough, and a clip too short for two is judged by whether the offset of its
/// whole sound stands out. Where that does not make it sure, all of the recording is searched.
private func measure(_ camera: Camera?, _ take: Take?) async -> Measurement {
    guard let camera else { return failed(noSound) }
    guard let take else { return failed(unreadableRecording) }

    let peak = offsetPeak(camera: camera.sound, recording: take.start)
    var agreement = Agreement.none
    var sure = false
    if let peak {
        agreement = pieceAgreement(camera: camera.pieces, recording: take.near, near: peak.seconds)
        sure = agreement.pieces >= 2 ? agreesWithTheExpected(agreement) : peak.isClear
    }
    if !sure {
        let found = search(camera, await take.everything())
        if agreesAmongMany(found) {
            agreement = found
            sure = true
        }
    }
    return measurement(peak: peak, agreement, sure: sure)
}

/// A clip against one of all the recordings: it must agree as one of many.
private func measureAmongMany(_ camera: Camera, start: [Float], _ all: Whole) -> Measurement {
    let agreement = search(camera, all)
    // One that does not agree enough is not taken: no offset is needed, and most are of this kind.
    guard agreesAmongMany(agreement) else {
        return Measurement(offset: .failed("The recording does not hold the clip's sound."),
                           agreement: agreement, sure: false)
    }
    return measurement(peak: offsetPeak(camera: camera.sound, recording: start), agreement, sure: true)
}

/// Comparisons run at the same time, and recordings held whole while they are searched: the
/// work is arithmetic on sound already read, and memory grows with both.
private let atOnce = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

/// Measures one clip against one recording, for a recording chosen by hand.
public func measureOffset(of clip: Clip, in recording: URL) async -> MeasuredOffset {
    let camera = (try? await monoSound(of: clip.url)).map(Camera.init)
    let take = await Take(recording)
    return await measure(camera, take).offset
}

/// The name a camera gives its clips, such as A002_01011542_C003.
private let cameraName = #"^[A-Za-z]\d{3}_\d{8}_C\d{3}$"#

/// Whether a recording is named after a clip, one of `clips` or one that is not there.
private func namedAfterAClip(_ recording: URL, _ clips: [Clip]) -> Bool {
    recording.deletingPathExtension().lastPathComponent.range(of: cameraName, options: .regularExpression) != nil
        || clips.contains { named(recording, for: $0) }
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

    var cameras: [Int: Camera] = [:]
    func camera(_ row: Int) async -> Camera? {
        if let found = cameras[row] { return found }
        let found = (try? await monoSound(of: clips[row].url)).map(Camera.init)
        cameras[row] = found
        return found
    }
    var compared: [Comparison] = []
    var held = Held()
    func note(_ row: Int, _ column: Int, _ found: Measurement) {
        compared.append(Comparison(clip: clips[row].url, recording: files[column],
                                   agreement: found.agreement, sure: found.sure))
    }
    func compare(_ row: Int, _ column: Int) async throws -> Measurement {
        try Task.checkCancellation()
        let take = await Take(files[column])
        let found = await measure(await camera(row), take)
        held.add(take?.whole)
        note(row, column, found)
        return found
    }

    // A recording with the clip's own name stays with that clip.
    var own: [Int: Int] = [:]
    for (row, clip) in clips.enumerated() {
        let used = Set(own.values)
        own[row] = files.indices.first { !used.contains($0) && named(files[$0], for: clip) }
    }

    // The others by length and order. A recording named after a clip is that clip's, not a
    // guess for another.
    let rows = clips.indices.filter { own[$0] == nil }
    let columns = files.indices.filter { !own.values.contains($0) && !namedAfterAClip(files[$0], clips) }
    let cost = durationCost(videos: rows.map { clips[$0].seconds }, recordings: columns.map { lengths[$0] })
    var pairs = alignInOrder(cost, skipPenalty: skipCost)
    var scores: [Int: [Int: Double]] = [:]
    do {
        // Only the starts are kept, and only until the choice is made.
        var starts: [Int: [Float]] = [:]
        for (row, close) in ambiguousCandidates(cost, pairs).sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            guard let heard = await camera(rows[row]) else { continue }
            for column in close {
                if starts[column] == nil { starts[column] = await Take(files[columns[column]])?.start }
                guard let start = starts[column] else { continue }
                scores[row, default: [:]][column] = similarity(heard.sound, start)
            }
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
    /// What the first choice of a clip that is not sure of it was found to be.
    var tried: [Int: Measurement] = [:]
    for row in clips.indices {
        if let column = own[row] {
            chosen[row] = (column, try await compare(row, column))
        } else if let column = first[row] {
            let found = try await compare(row, column)
            if found.sure { chosen[row] = (column, found) } else { tried[row] = found }
        }
        if chosen[row] != nil { await settled() } else { open.append(row) }
    }

    // What is still open is searched for in every recording no clip is sure of.
    let taken = Set(own.values).union(chosen.values.map(\.column))
    // Recording by recording, a few at a time, each let go after every open clip has been
    // compared with it: the sound of a searched recording is large.
    var listening: [(row: Int, heard: Camera)] = []
    for row in open {
        if let heard = await camera(row) { listening.append((row, heard)) }
    }
    let free = files.indices.filter { column in
        !taken.contains(column) && listening.contains { first[$0.row] != column }
    }
    var results: [(row: Int, column: Int, found: Measurement)] = []
    let settledBefore = done
    for lower in stride(from: 0, to: free.count, by: atOnce) {
        let batch = free[lower..<min(lower + atOnce, free.count)]
        var work: [(row: Int, column: Int, heard: Camera, start: [Float], all: Whole)] = []
        for column in batch {
            try Task.checkCancellation()
            guard let take = await Take(files[column]) else { continue }
            let all = await take.everything()
            held.add(all)
            for (row, heard) in listening where first[row] != column {
                work.append((row, column, heard, take.start, all))
            }
        }
        await withTaskGroup(of: (Int, Int, Measurement)?.self) { group in
            var waiting = work.makeIterator()
            func startNext() {
                guard let next = waiting.next() else { return }
                group.addTask {
                    Task.isCancelled
                        ? nil : (next.row, next.column, measureAmongMany(next.heard, start: next.start, next.all))
                }
            }
            for _ in 0..<atOnce { startNext() }
            for await result in group {
                if let result { results.append(result) }
                startNext()
            }
        }
        try Task.checkCancellation()
        // The clips done, as far as the recordings searched amount to whole clips.
        while done < settledBefore + open.count * (lower + batch.count) / free.count { await settled() }
    }
    while done < clips.count { await settled() }
    // In the order of the clips, so that nothing depends on which comparison ended first.
    results.sort { ($0.row, $0.column) < ($1.row, $1.column) }
    var candidates: [(row: Int, column: Int, found: Measurement)] = []
    for result in results {
        note(result.row, result.column, result.found)
        if result.found.sure { candidates.append(result) }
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
    return SoundMatching(matches: matches, unreadable: unreadable, compared: compared, recordingsHeld: held.most)
}
