import AVFoundation
import BrawKit

let usage = """
usage:
  braw-test probe FILE
  braw-test export A B --lut FILE [--a START:END] [--b START:END] [--wav FILE --offset SECONDS] OUT.mp4
  braw-test play A B [--lut FILE] [--a START:END] [--b START:END] [--wav FILE --offset SECONDS]
  braw-test bench FILE
  braw-test make-test-clips FOLDER [--size WIDTHxHEIGHT] [--frames N]
"""

/// Splits "--name value" options from positional arguments.
func parse(_ arguments: [String], allowed: Set<String>) throws -> ([String], [String: String]) {
    var positional: [String] = []
    var options: [String: String] = [:]
    var i = 0
    while i < arguments.count {
        if arguments[i].hasPrefix("--") {
            guard allowed.contains(arguments[i]), i + 1 < arguments.count else { throw Failure("bad option \(arguments[i])\n\(usage)") }
            options[arguments[i]] = arguments[i + 1]
            i += 2
        } else {
            positional.append(arguments[i])
            i += 1
        }
    }
    return (positional, options)
}

func file(_ path: String) -> URL { URL(fileURLWithPath: path) }

func request(_ a: String, _ b: String, _ options: [String: String]) throws -> CutRequest {
    var request = CutRequest(a: file(a), b: file(b))
    request.rangeA = try options["--a"].map { try FrameRange($0) }
    request.rangeB = try options["--b"].map { try FrameRange($0) }
    request.lut = options["--lut"].map(file)
    request.wav = options["--wav"].map(file)
    if let text = options["--offset"] {
        guard let offset = Double(text), request.wav != nil else { throw Failure("--offset needs a number and --wav") }
        request.offset = offset
    }
    return request
}

func run() async throws -> Int32 {
    var arguments = Array(CommandLine.arguments.dropFirst())
    guard !arguments.isEmpty else { print(usage); return 2 }
    let command = arguments.removeFirst()
    registerProfessionalFormats()
    let cutOptions: Set = ["--a", "--b", "--lut", "--wav", "--offset"]
    switch command {
    case "probe" where arguments.count == 1:
        let result = await probe(file(arguments[0]))
        print(result.lines.joined(separator: "\n"))
        return result.ok ? 0 : 1
    case "export":
        let (paths, options) = try parse(arguments, allowed: cutOptions)
        guard paths.count == 3, options["--lut"] != nil else { break }
        let out = file(paths[2])
        guard !paths[0...1].map({ file($0).standardizedFileURL }).contains(out.standardizedFileURL) else {
            throw Failure("OUT must not be one of the sources")
        }
        guard out.pathExtension.lowercased() == "mp4" else { throw Failure("OUT must end in .mp4") }
        let cut = try await Cut(try request(paths[0], paths[1], options))
        let clock = ContinuousClock()
        let time = try await clock.measure { try await cut.export(to: out) }
        let check = try await OutputCheck(out)
        print(String(format: "exported %d frames in %.3f s", cut.frameCount, time / .seconds(1)))
        print("output: \(check)")
        let problems = check.problems(expected: cut)
        print(problems.isEmpty ? "check: OK" : "check: FAILED: \(problems.joined(separator: "; "))")
        return problems.isEmpty ? 0 : 1
    case "play":
        let (paths, options) = try parse(arguments, allowed: cutOptions)
        guard paths.count == 2 else { break }
        let cut = try await Cut(try request(paths[0], paths[1], options))
        print(try await playHeadless(cut))
        return 0
    case "bench" where arguments.count == 1:
        print(try await bench(file(arguments[0])).joined(separator: "\n"))
        return 0
    case "make-test-clips":
        let (paths, options) = try parse(arguments, allowed: ["--size", "--frames"])
        guard paths.count == 1 else { break }
        let size = (options["--size"] ?? "320x180").split(separator: "x").compactMap { Int($0) }
        let frames = Int(options["--frames"] ?? "48") ?? 0
        guard size.count == 2, frames > 0 else { break }
        let folder = file(paths[0])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The colour ramp restarts every 48 frames.
        try await TestMedia.writeClip(to: folder.appendingPathComponent("a.mov"), frames: frames, width: size[0], height: size[1]) { TestMedia.colourA($0 % 48) }
        try await TestMedia.writeClip(to: folder.appendingPathComponent("b.mov"), frames: frames, width: size[0], height: size[1]) { TestMedia.colourB($0 % 48) }
        try TestMedia.writeWAV(to: folder.appendingPathComponent("event.wav"), seconds: 5, burstAt: 1)
        print("wrote a.mov, b.mov, event.wav in \(folder.path)")
        return 0
    default:
        break
    }
    print(usage)
    return 2
}

do {
    exit(try await run())
} catch {
    FileHandle.standardError.write(Data("error: \(describe(error))\n".utf8))
    exit(1)
}
