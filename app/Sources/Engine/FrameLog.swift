import CoreMedia

/// What the reader handed an export for the picture, kept so that an export that stops short
/// can say which frames are missing and what came for them.
struct FrameLog {
    let rate: FrameRate
    private var pictures: [Int: Int] = [:]
    private var bare: [(frame: Int?, what: String)] = []

    init(rate: FrameRate) { self.rate = rate }

    /// A sample with a picture, shown at `time`.
    mutating func picture(at time: CMTime) { pictures[nearest(time) ?? -1, default: 0] += 1 }

    /// A sample without a picture, which the export does not write.
    mutating func noPicture(at time: CMTime, _ what: String) { bare.append((nearest(time), what)) }

    private func nearest(_ time: CMTime) -> Int? {
        time.isNumeric ? Int((time.seconds * rate.perSecond).rounded()) : nil
    }

    /// The sentences after "The export has ... frames": the first few missing frames.
    func missing(of count: Int) -> String {
        var lines: [String] = []
        let gone = (0..<count).filter { pictures[$0] == nil }
        for frame in gone.prefix(4) {
            let came = bare.filter { $0.frame == frame }.map(\.what)
            lines.append("Frame \(frame) is missing: the reader returned "
                + (came.isEmpty ? "no sample for it." : "only " + came.joined(separator: " and ") + "."))
        }
        if gone.count > 4 { lines.append("\(gone.count - 4) more frames are missing.") }
        let twice = pictures.filter { $0.value > 1 || $0.key < 0 || $0.key >= count }.keys.sorted()
        if !twice.isEmpty { lines.append("Pictures twice or outside the film: \(twice.prefix(4)).") }
        let elsewhere = bare.filter { sample in !gone.contains { $0 == sample.frame } }
        if !elsewhere.isEmpty {
            lines.append("Samples without a picture elsewhere: "
                + elsewhere.prefix(4).map { "\($0.what) at frame \($0.frame.map(String.init) ?? "none")" }
                .joined(separator: ", ") + ".")
        }
        return lines.joined(separator: " ")
    }
}

/// A sample without a picture, in the words of its own header.
func describeBare(_ buffer: CMSampleBuffer) -> String {
    func keys(_ mode: CMAttachmentMode) -> [String] {
        (CMCopyDictionaryOfAttachments(allocator: nil, target: buffer, attachmentMode: mode) as? [String: Any])?
            .keys.sorted() ?? []
    }
    let notes = keys(kCMAttachmentMode_ShouldPropagate) + keys(kCMAttachmentMode_ShouldNotPropagate)
    return "a sample without a picture (\(buffer.numSamples) samples, \(buffer.totalSampleSize) bytes"
        + (notes.isEmpty ? ")" : ", \(notes.joined(separator: " ")))")
}
