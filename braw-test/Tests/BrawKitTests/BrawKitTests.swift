import AVFoundation
import Testing
@testable import BrawKit

/// A LUT of the given size whose output is `map` of the input.
private func cubeText(size: Int, header: String = "", _ map: (SIMD3<Float>) -> SIMD3<Float>) -> String {
    var lines = ["# comment", "TITLE \"test\"", header, "LUT_3D_SIZE \(size)"]
    for b in 0..<size {
        for g in 0..<size {
            for r in 0..<size {
                let v = map(SIMD3(Float(r), Float(g), Float(b)) / Float(size - 1))
                lines.append("\(v.x) \(v.y) \(v.z)")
            }
        }
    }
    return lines.joined(separator: "\r\n")
}

@Test func cubeParsing() throws {
    let cube = try Cube(text: cubeText(size: 3, header: "DOMAIN_MIN 0.0 0.0 0.0") { SIMD3($0.y, $0.z, $0.x) })
    #expect(cube.size == 3)
    #expect(cube.values.count == 27)
    // Red runs fastest: entry 1 is input (0.5, 0, 0), which this LUT maps to (0, 0, 0.5).
    #expect(cube.values[1] == SIMD3(0, 0, 0.5))
    #expect(cube.data.count == 27 * 4 * 4)
    #expect(cube.sample(SIMD3(0.25, 0.5, 0.75)) == SIMD3(0.5, 0.75, 0.25))
}

@Test func cubeRefusesWhatItCannotRead() {
    #expect(throws: Failure.self) { try Cube(text: "LUT_3D_SIZE 2\n0 0 0") }
    #expect(throws: Failure.self) { try Cube(text: "LUT_1D_SIZE 2\n0 0 0\n1 1 1") }
    #expect(throws: Failure.self) { try Cube(text: cubeText(size: 2, header: "DOMAIN_MAX 2 2 2") { $0 }) }
    #expect(throws: Failure.self) { try Cube(text: "LUT_3D_SIZE 129") }
}

@Test func cutFrameNumbers() throws {
    let range = try FrameRange("12:60")
    #expect(range.start == 12 && range.end == 60 && range.count == 48)
    #expect(throws: Failure.self) { try FrameRange("60:12") }
    #expect(throws: Failure.self) { try FrameRange("12") }
    #expect(throws: Failure.self) { try FrameRange("0:49").checked(clipFrames: 48) }
    #expect(try FrameRange("0:48").checked(clipFrames: 48).count == 48)
}

@Test func wavOffsetSign() {
    // Positive: the event is later in the WAV, so the start of the WAV is skipped.
    let later = AudioPlacement(offset: 0.5, timelineDuration: 2, wavDuration: 10)
    #expect(later?.sourceStart == 0.5 && later?.timelineStart == 0 && later?.duration == 2)
    let earlier = AudioPlacement(offset: -0.5, timelineDuration: 2, wavDuration: 10)
    #expect(earlier?.sourceStart == 0 && earlier?.timelineStart == 0.5 && earlier?.duration == 1.5)
    #expect(AudioPlacement(offset: 11, timelineDuration: 2, wavDuration: 10) == nil)
}

private func scratch() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("braw-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

private func pixels(_ url: URL) async throws -> [SIMD3<Int>] {
    let clip = try await ClipInfo(url)
    var out: [SIMD3<Int>] = []
    try decodeFrames(clip.asset, track: clip.video) { buffer, _ in out.append(centrePixel(buffer)); return true }
    return out
}

private func close(_ a: SIMD3<Int>, _ b: SIMD3<Int>, _ tolerance: Int = 2) -> Bool {
    (0..<3).allSatisfy { abs(a[$0] - b[$0]) <= tolerance }
}

private func makeClips(_ folder: URL) async throws -> CutRequest {
    let a = folder.appendingPathComponent("a.mov")
    let b = folder.appendingPathComponent("b.mov")
    try await TestMedia.writeClip(to: a, colour: TestMedia.colourA)
    try await TestMedia.writeClip(to: b, colour: TestMedia.colourB)
    var request = CutRequest(a: a, b: b)
    request.rangeA = FrameRange(start: 6, end: 30)
    request.rangeB = FrameRange(start: 12, end: 48)
    return request
}

@Test func exportEndToEnd() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    var request = try await makeClips(folder)
    // Rotate the channels: out = (g, b, r). A wrong entry order or a missing LUT shows at once.
    let lut = folder.appendingPathComponent("rotate.cube")
    try cubeText(size: 17) { SIMD3($0.y, $0.z, $0.x) }.write(to: lut, atomically: true, encoding: .utf8)
    request.lut = lut

    let cut = try await Cut(request)
    #expect(cut.frameCount == 60)
    let out = folder.appendingPathComponent("out.mp4")
    try await cut.export(to: out)
    let check = try await OutputCheck(out)
    #expect(check.problems(expected: cut) == [])
    #expect(check.hasAudio)

    let got = try await pixels(out)
    try #require(got.count == 60)
    // Neighbouring source frames differ by 4 code values, so a tolerance of 2 catches an off-by-one.
    func rotated(_ c: SIMD3<Int>) -> SIMD3<Int> { SIMD3(c.y, c.z, c.x) }
    for (output, source) in [
        (0, TestMedia.colourA(6)), (23, TestMedia.colourA(29)),   // last frame of A
        (24, TestMedia.colourB(12)), (59, TestMedia.colourB(47)), // first frame of B
    ] {
        print("frame \(output): got \(got[output]), expected \(rotated(source))")
        #expect(close(got[output], rotated(source)), "frame \(output): got \(got[output]), expected \(rotated(source))")
    }
}

private let blackmagicLUT = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/LUT/Blackmagic Design/Blackmagic Gen 5 Film to Video.cube"

@Test(.enabled(if: FileManager.default.fileExists(atPath: blackmagicLUT)))
func blackmagicLUTValue() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    var request = try await makeClips(folder)
    request.lut = URL(fileURLWithPath: blackmagicLUT)
    let cut = try await Cut(request)
    let out = folder.appendingPathComponent("out.mp4")
    try await cut.export(to: out)
    let got = try await pixels(out)
    try #require(got.count == 60)
    let input = TestMedia.colourA(20)
    let value = try Cube(contentsOf: request.lut!).sample(SIMD3(Float(input.x), Float(input.y), Float(input.z)) / 255)
    print("Blackmagic LUT: input \(input), output \(got[14]), trilinear lookup \(value * 255)")
    let expected = SIMD3(Int((value.x * 255).rounded()), Int((value.y * 255).rounded()), Int((value.z * 255).rounded()))
    #expect(close(got[14], expected), "got \(got[14]), expected \(expected), input \(input)")
}

@Test(arguments: [(0.5, 0.5), (-0.5, 1.5), (0.0, 1.0)])
func wavInExport(offset: Double, expected: Double) async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    var request = try await makeClips(folder)
    let wav = folder.appendingPathComponent("event.wav")
    try TestMedia.writeWAV(to: wav, seconds: 5, burstAt: 1)
    request.wav = wav
    request.offset = offset
    let cut = try await Cut(request)
    let out = folder.appendingPathComponent("out.mp4")
    try await cut.export(to: out)
    let time = try #require(try await firstSoundTime(out))
    #expect(abs(time - expected) < 0.03, "sound at \(time) s, expected \(expected) s")
}

@Test func probeReportsAFileItCannotOpen() async throws {
    let folder = try scratch()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("broken.mov")
    try Data(repeating: 0, count: 4096).write(to: file)
    let result = await probe(file)
    #expect(!result.ok)
    #expect(result.lines.last?.hasPrefix("result: FAILED: ") == true)
}
