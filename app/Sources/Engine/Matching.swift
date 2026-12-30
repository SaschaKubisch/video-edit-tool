import AVFoundation

// Which recording belongs to which clip: the rule of the Python tool's matcher.py, ported.
// Recording order is the natural order of the file names, and pairs never cross. Lengths
// decide; where several lengths are close, the sound decides.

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
    /// How clear the match is, from 0 to 1: the choice of the recording, and at most
    /// `unclearOffset` where the offset has no clear peak.
    public let certainty: Double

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

/// The highest certainty of a match whose offset has no clear peak.
public let unclearOffset = 0.25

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

/// How clear the choice for each paired video is, from 0 to 1: the lead of its score, or of
/// its length, over the next best recording in its window.
func certainties(_ cost: [[Double]], scores: [Int: [Int: Double]], pairs: [Int: Int]) -> [Int: Double] {
    var found: [Int: Double] = [:]
    for (row, window) in windows(pairs, recordings: cost.first?.count ?? 0) {
        let column = pairs[row]!
        let chosen = cost[row][column]
        var others = [Double]()
        for j in cost[row].indices where j != column { others.append(window.contains(j) ? cost[row][j] : .infinity) }
        var certainty = 1.0
        if let byColumn = scores[row], let own = byColumn[column], byColumn.count >= 2 {
            certainty = (own - byColumn.filter { $0.key != column }.values.max()!) / 0.2
        } else if let next = others.min() {
            certainty = (next - chosen) / 5
        }
        certainty = min(max(certainty, 0), 1)
        if chosen >= 30 { certainty = min(certainty, 0.1) } else if chosen >= 10 { certainty = min(certainty, 0.25) }
        found[row] = certainty
    }
    return found
}

// MARK: - Matching

private let noSound = MeasuredOffset.failed("The clip has no camera sound to compare with.")

/// `isClear` is false only for an offset without a clear peak.
private func measured(camera: [Float]?, recording: [Float]?) -> (offset: MeasuredOffset, isClear: Bool) {
    guard let camera else { return (noSound, true) }
    guard let recording else { return (.failed("The recording cannot be read."), true) }
    guard let found = offsetPeak(camera: camera, recording: recording) else {
        return (.failed("No common sound was found: one of the two is silent or too short."), true)
    }
    return (.seconds(found.seconds), found.isClear)
}

/// Measures one clip against one recording, for a recording chosen by hand.
public func measureOffset(of clip: Clip, in recording: URL) async -> MeasuredOffset {
    let camera = try? await monoSound(of: clip.url)
    let sound = try? await monoSound(of: recording)
    return measured(camera: camera, recording: sound).offset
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

    let cost = durationCost(videos: clips.map(\.seconds), recordings: lengths)
    var pairs = alignInOrder(cost, skipPenalty: skipCost)

    var kept: [URL: [Float]] = [:]
    func sound(_ url: URL) async -> [Float]? {
        if let found = kept[url] { return found }
        let found = try? await monoSound(of: url)
        kept[url] = found
        return found
    }

    var scores: [Int: [Int: Double]] = [:]
    for (row, columns) in ambiguousCandidates(cost, pairs).sorted(by: { $0.key < $1.key }) {
        try Task.checkCancellation()
        guard let camera = await sound(clips[row].url) else { continue }
        for column in columns {
            guard let recording = await sound(files[column]) else { continue }
            scores[row, default: [:]][column] = similarity(camera, recording)
        }
    }
    if !scores.isEmpty { pairs = resolve(cost, scores: scores) }
    let sure = certainties(cost, scores: scores, pairs: pairs)

    var matches: [URL: SoundMatch?] = [:]
    for (row, clip) in clips.enumerated() {
        try Task.checkCancellation()
        if let column = pairs[row] {
            let camera = await sound(clip.url)
            let recording = await sound(files[column])
            let found = measured(camera: camera, recording: recording)
            let certainty = sure[row] ?? 0
            matches.updateValue(SoundMatch(recording: files[column], measured: found.offset,
                                           certainty: found.isClear ? certainty : min(certainty, unclearOffset)),
                                forKey: clip.url)
        } else {
            matches.updateValue(nil, forKey: clip.url)
        }
        kept[clip.url] = nil
        await progress?(row + 1, clips.count)
    }
    return SoundMatching(matches: matches, unreadable: unreadable)
}
