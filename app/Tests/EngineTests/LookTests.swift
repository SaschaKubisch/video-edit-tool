import AVFoundation
import Foundation
import simd
import Testing
import TestClips
@testable import Engine
@testable import FilmDocuments

private let sample = "/Applications/Blackmagic RAW/Blackmagic RAW SDK/Media/sample"

private func have(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

/// Colours per clip: what a file says, what the user chose, and the looks.
@Suite struct LookTests {
    init() { registerProfessionalFormats() }

    // MARK: - What a clip's file says

    private func decided(raw: Bool = true, transfer: String? = "ITU_R_709_2", lutMode: String? = "Disabled",
                         _ metadata: [String: String], sidecar: String? = nil) -> Gamma.Kind {
        Gamma.decide(raw: raw, transfer: transfer, lutMode: lutMode, metadata: metadata, sidecar: sidecar).kind
    }

    @Test func aCameraClipsGammaComesFromItsMetadataAndNeverFromItsTags() {
        #expect(decided(logMetadata) == .log)
        // The decoder tags log pictures Rec.709: without the metadata that says nothing.
        #expect(decided([:]) == .unknown)
        #expect(decided(["viewing_gamma": "Blackmagic Design Video"]) == .converted)
        #expect(decided(["viewing_gamma": "Blackmagic Design Extended Video"]) == .converted)
        #expect(decided(["viewing_gamma": "Blackmagic Design Custom"]) == .unknown)
        // The looks are for generation 5 only.
        #expect(decided(["viewing_gamma": "Blackmagic Design Film", "viewing_bmdgen": "4"]) == .unknown)
        #expect(decided(["viewing_gamma": "Blackmagic Design Film"]) == .unknown)
        // A LUT the decoder applies makes the picture converted.
        #expect(decided(lutMode: "Embedded", logMetadata) == .converted)
        #expect(decided(lutMode: "Sidecar", logMetadata) == .converted)
        #expect(decided(lutMode: "Something new", logMetadata) == .unknown)
    }

    @Test func aSidecarBesideTheClipOverridesItsMetadata() {
        // A sidecar's LUT strings hold raw line breaks, as Blackmagic's do.
        let video = "{\n\t\"post_3dlut_sidecar_data\": \"0 0 0\n 1 1 1\",\n\t\"viewing_gamma\": \"Blackmagic Design Video\"\n}"
        #expect(decided(logMetadata, sidecar: video) == .converted)
        #expect(decided(["viewing_gamma": "Blackmagic Design Video", "viewing_bmdgen": "5"],
                        sidecar: "{ \"viewing_gamma\": \"Blackmagic Design Film\" }") == .log)
        #expect(decided(logMetadata, sidecar: "{ \"viewing_bmdgen\": 4 }") == .unknown)
    }

    @Test func normalVideoIsConvertedAndAnythingElseIsAsked() {
        #expect(decided(raw: false, lutMode: nil, [:]) == .converted)
        #expect(decided(raw: false, transfer: "IEC_sRGB", lutMode: nil, [:]) == .converted)
        #expect(decided(raw: false, transfer: nil, lutMode: nil, [:]) == .unknown)
        #expect(decided(raw: false, transfer: "ITU_R_2100_HLG", lutMode: nil, [:]) == .unknown)
        // A Blackmagic camera's ProRes is tagged Rec.709 also when it holds log.
        #expect(decided(raw: false, lutMode: nil, ["manufacturer": "Blackmagic Design"]) == .unknown)
    }

    @Test func theGammaIsReadFromAFile() async throws {
        let clips = try TemporaryFolder()
        func read(_ name: String, metadata: [String: String] = [:], tagged: Bool = true) async throws -> Gamma {
            let url = clips.url.appendingPathComponent(name)
            try await TestClips.write(to: url, frames: 4, width: 64, height: 36, fps: 24, metadata: metadata,
                                      tagged: tagged)
            return await readGamma(url)
        }
        #expect(try await read("log.mov", metadata: logMetadata).kind == .log)
        #expect(try await read("video.mov").kind == .converted)
        #expect(try await read("untagged.mov", tagged: false).kind == .unknown)
        // The name of the file decides nothing.
        #expect(try await read("named.mp4").kind == .converted)
        let text = clips.url.appendingPathComponent("not a video.braw")
        try Data("not a video".utf8).write(to: text)
        #expect(await readGamma(text).kind == .unknown)
    }

    @Test(.enabled(if: have(sample + ".braw"), "Blackmagic's sample is not installed"))
    func blackmagicsSampleArrivesConvertedAndItsSidecarCounts() async throws {
        let clips = try TemporaryFolder()
        let copy = clips.url.appendingPathComponent("sample.braw")
        try FileManager.default.copyItem(atPath: sample + ".braw", toPath: copy.path)
        #expect(await readGamma(copy).kind == .converted, "its own 3D LUT is applied")
        // Without that LUT and with Film gamma it is log, but of generation 4.
        let sidecar = clips.url.appendingPathComponent("sample.sidecar")
        func write(_ generation: Int) throws {
            try """
                { "post_3dlut_mode": "Disabled", "viewing_gamma": "Blackmagic Design Film",
                  "viewing_bmdgen": \(generation) }
                """.write(to: sidecar, atomically: true, encoding: .utf8)
        }
        try write(4)
        #expect(await readGamma(copy).kind == .unknown)
        try write(5)
        #expect(await readGamma(copy).kind == .log)
    }

    // MARK: - The choice and the film

    private func clip(_ name: String, in folder: TemporaryFolder, metadata: [String: String] = [:]) async throws -> Clip {
        let url = folder.url.appendingPathComponent(name)
        try await TestClips.write(to: url, frames: 12, width: 64, height: 36, fps: 24, metadata: metadata)
        return try await openClip(url)
    }

    @Test func theUsersWordCountsOverTheFile() throws {
        let url = URL(fileURLWithPath: "/clips/a.braw")
        var colour = FilmColour()
        #expect(colour.looks(for: url, gamma: .log))
        #expect(!colour.looks(for: url, gamma: .converted))
        #expect(!colour.looks(for: url, gamma: .unknown))
        try colour.apply(.clip(url, .log))
        #expect(colour.looks(for: url, gamma: .unknown))
        try colour.apply(.clip(url, .asRecorded))
        #expect(!colour.looks(for: url, gamma: .log))
        try colour.apply(.clip(url, nil))
        #expect(colour == FilmColour())
    }

    @Test func onlyALogClipGoesThroughTheLooksAndAFilmWithoutOneNeedsNoLUT() async throws {
        let folder = try TemporaryFolder()
        let log = try await clip("log.mov", in: folder, metadata: logMetadata)
        let plain = try await clip("plain.mov", in: folder)
        let nowhere = LookFiles(gen5: folder.url.appendingPathComponent("no.cube"),
                                arriRec709: folder.url.appendingPathComponent("no.dat"))
        var film = Film(rate: log.rate, size: FrameSize(width: 64, height: 36))
        try film.apply(.append(plain, start: 0, count: 2))
        // No LUT is looked for, and nothing goes through the compositor.
        #expect(try await composition(for: film, looks: nowhere).videoComposition == nil)

        try film.apply(.append(log, start: 0, count: 2))
        for base in BaseLook.allCases {
            try film.apply(.colour(.base(base)))
            await #expect(performing: { try await composition(for: film, looks: nowhere) }, throws: {
                describe($0).contains("is missing") && describe($0).contains(folder.url.lastPathComponent)
            })
        }

        let cube = try cubeFile(in: folder, "look.cube") { $0 }
        try film.apply(.colour(.base(.gen5)))
        let composed = try await composition(for: film, looks: LookFiles(gen5: cube, arriRec709: cube))
        let stretches = try #require(composed.videoComposition?.instructions as? [LookInstruction])
        #expect(stretches.map(\.cubes.count) == [0, 1])

        // A creative LUT is a second step on the log clip only; a missing one is not left out.
        try film.apply(.colour(.creative(folder.url.appendingPathComponent("gone.cube"))))
        await #expect(performing: {
            try await composition(for: film, looks: LookFiles(gen5: cube, arriRec709: cube))
        }, throws: { describe($0).contains("gone.cube") })
        try film.apply(.colour(.creative(cube)))
        let both = try await composition(for: film, looks: LookFiles(gen5: cube, arriRec709: cube))
        #expect((both.videoComposition?.instructions as? [LookInstruction])?.map(\.cubes.count) == [0, 2])
    }

    @Test func aBrokenLUTIsRefusedAndNotMisread() throws {
        let folder = try TemporaryFolder()
        func refused(_ text: String) throws -> String {
            let url = folder.url.appendingPathComponent("\(UUID()).cube")
            try text.write(to: url, atomically: true, encoding: .utf8)
            do {
                _ = try creativeCube(url)
                return ""
            } catch {
                return describe(error)
            }
        }
        let eight = Array(repeating: "0 0 0", count: 8).joined(separator: "\n")
        #expect(try refused("LUT_3D_SIZE 2\n" + eight) == "")
        #expect(try refused("LUT_3D_SIZE 2\n0 0 0").contains("1 colours, not 8"))
        #expect(try refused("LUT_1D_SIZE 2\n0 0 0").contains("not supported"))
        #expect(try refused("LUT_3D_SIZE 2\nDOMAIN_MAX 4 4 4\n" + eight).contains("not supported"))
        #expect(try refused("LUT_3D_SIZE 2\nLUT_IN_VIDEO_RANGE\n" + eight).contains("not supported"))
        #expect(try refused("nothing of the kind").contains("not supported"))
    }

    // MARK: - Steps to undo and the film's file

    @MainActor @Test func eachChoiceIsAnEditOfTheFilmThatCanBeUndone() async throws {
        let folder = try TemporaryFolder()
        let clip = try await clip("a.mov", in: folder)
        let document = FilmDocument()
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: 12))
        document.note { $0.film = film }
        func perform(_ name: String, _ edit: ColourEdit) throws {
            try document.perform(name) { try $0.film?.apply(.colour(edit)) }
        }

        try perform("Set Clip Colour", .clip(clip.url, .log))
        try perform("Change Look", .base(.arri))
        try perform("Add LUT", .creative(folder.url.appendingPathComponent("warm.cube")))

        let undo = try #require(document.undoManager)
        #expect(undo.undoMenuItemTitle.contains("Add LUT"))
        undo.undo()
        #expect(document.film?.colour.creative == nil && document.film?.colour.base == .arri)
        undo.undo()
        #expect(undo.undoMenuItemTitle.contains("Set Clip Colour"))
        undo.undo()
        #expect(document.film?.colour == FilmColour())
        undo.redo()
        #expect(document.film?.colour.chosen == [clip.url: .log])
        document.undoManager?.removeAllActions()
    }

    @Test func aMovedClipKeepsWhatWasSaidAboutIt() async throws {
        let folder = try TemporaryFolder()
        let moved = try TemporaryFolder()
        let old = try await clip("a.mov", in: folder), new = try await clip("a.mov", in: moved)
        var film = Film(rate: old.rate)
        try film.apply(.append(old, start: 0, count: 12))
        try film.apply(.colour(.clip(old.url, .log)))
        try film.apply(.relink(missing: old.url, file: new))
        #expect(film.colour.chosen == [new.url: .log])
    }

    @Test func theChoicesAreSavedWithTheFilmAndOlderFilmsStillOpen() async throws {
        let folder = try TemporaryFolder()
        let clip = try await clip("a.mov", in: folder)
        var film = Film(rate: clip.rate)
        try film.apply(.append(clip, start: 0, count: 12))

        // Nothing chosen: the file is what it was before this version.
        let plain = try FilmFile.data(for: film)
        #expect(!String(decoding: plain, as: UTF8.self).contains("colour"))
        #expect(try FilmFile.film(from: plain)?.colour == FilmColour())

        try film.apply(.colour(.clip(clip.url, .asRecorded)))
        try film.apply(.colour(.base(.arri)))
        try film.apply(.colour(.creative(folder.url.appendingPathComponent("warm.cube"))))
        let saved = try FilmFile.data(for: film)
        #expect(try FilmFile.film(from: saved) == film)

        // Chosen before the first clip.
        let loose = try FilmFile.data(for: nil, looseColour: film.colour)
        #expect(try FilmFile.film(from: loose) == nil)
        #expect(try FilmFile.looseColour(from: loose) == film.colour)

        let strange = String(decoding: saved, as: UTF8.self).replacingOccurrences(of: "\"arri\"", with: "\"sepia\"")
        #expect(throws: Failure.self) { try FilmFile.film(from: Data(strange.utf8)) }
    }

    // MARK: - The ARRI look

    /// Blackmagic's table "Mapping Values" of the Technical Reference.
    @Test func theBlackmagicCurveGivesThePublishedValues() {
        let table: [(Double, Double)] = [
            (0, 0.0924657534246575), (0.18, 0.3835616438356165), (1, 0.5304896249573048),
            (10, 0.7302219538415439), (40, 0.8506949973834717), (100, 0.9303398518999735), (222.86, 1),
        ]
        for (light, value) in table {
            #expect(abs(ArriConversion.blackmagicFilm(linear: light) - value) < 1e-5, "\(light)")
            // 222.86 is rounded in the table.
            #expect(abs(ArriConversion.linear(blackmagicFilm: value) - light) < max(light, 1) * 1e-4, "\(value)")
        }
    }

    /// ARRI's document: 18% grey is 400/1023; black is 0.0928; the straight and the log part
    /// meet at e * cut + f = 0.149658.
    @Test func theLogCCurveGivesThePublishedValues() {
        #expect(abs(ArriConversion.logC(linear: 0.18) - 400.0 / 1023) < 0.0005)
        #expect(abs(ArriConversion.logC(linear: 0) - 0.0928) < 0.0001)
        #expect(abs(ArriConversion.logC(linear: 0.010591) - 0.149658) < 0.00001)
        #expect(abs(ArriConversion.logC(linear: 0.010592) - 0.149658) < 0.00001)
    }

    /// Both makers publish their gamut against CIE XYZ with a D65 white: grey stays grey,
    /// and a matrix taken wrongly (by columns, or inverted) would not keep it.
    @Test func greyStaysGreyAndTheGamutsAreTheRightWayRound() {
        for value in [0.1, 0.3835616438356165, 0.53, 0.9] {
            let out = ArriConversion.logC(blackmagic: SIMD3(repeating: value))
            #expect(abs(out.x - out.y) < 0.001 && abs(out.y - out.z) < 0.001, "\(value): \(out)")
        }
        // Middle grey of the one is middle grey of the other.
        let grey = ArriConversion.logC(blackmagic: SIMD3(repeating: 0.3835616438356165))
        #expect(abs(grey.y - 400.0 / 1023) < 0.001)
        // Blackmagic's red has the published chromaticity, and lies just outside ALEXA's
        // gamut: the values are those of the two published matrices multiplied by hand.
        let xyz = ArriConversion.blackmagicToXYZ * SIMD3(1.0, 0, 0)
        #expect(abs(xyz.x / xyz.sum() - 0.7177215) < 0.0001, "Blackmagic's red x")
        let red = ArriConversion.gamut * SIMD3(1.0, 0, 0)
        #expect(simd_reduce_max(simd_abs(red - SIMD3(0.9617, -0.0196, -0.0290))) < 0.0001, "\(red)")
    }

    @Test func aDatLUTIsReadWithBlueFastest() throws {
        var lines = ["3DLUTSIZE 2", ""]
        for red in 0..<2 {
            for green in 0..<2 {
                for blue in 0..<2 { lines.append("\(red) \(green) \(blue)") }
            }
        }
        let cube = try Cube(dat: lines.joined(separator: "\n"))
        #expect(cube.sample(SIMD3(1, 0, 0)) == SIMD3(1, 0, 0))
        #expect(cube.sample(SIMD3(0, 0, 1)) == SIMD3(0, 0, 1))
    }

    /// The combined LUT against the formulas followed by ARRI's LUT, over colours that fall
    /// between its points. In levels of 255.
    ///
    /// Judged on the colours of real surfaces: light that is not negative in Rec.709. Values
    /// of the input cube beyond those come out of the matrix as negative light, which the
    /// curve and ARRI's LUT clip; the table has a kink there that no size of cube follows.
    /// The whole input cube is measured too and printed.
    @Test(.enabled(if: have(LookFiles.installed.arriRec709.path), "Resolve's ARRI LUT is not installed"))
    func oneCubeIsCloseToTheTwoStepsDoneOneAfterTheOther() throws {
        let rec709 = try Cube(dat: String(contentsOf: LookFiles.installed.arriRec709, encoding: .utf8))
        // An odd number, so that the samples do not fall on the points of either cube.
        let steps = 33
        var whole: [SIMD3<Double>] = []
        for r in 0..<steps {
            for g in 0..<steps {
                for b in 0..<steps {
                    whole.append((SIMD3(Double(r), Double(g), Double(b)) + 0.5) / Double(steps))
                }
            }
        }
        // Rec.709 light from 2% grey to 8 times white, as a Blackmagic camera encodes it.
        // IEC 61966-2-1: linear Rec.709 to XYZ.
        let rec709ToXYZ = double3x3(rows: [
            SIMD3(0.4124564, 0.3575761, 0.1804375), SIMD3(0.2126729, 0.7151522, 0.0721750),
            SIMD3(0.0193339, 0.1191920, 0.9503041),
        ])
        let toCamera = ArriConversion.blackmagicToXYZ.inverse * rec709ToXYZ
        var random = SeededRandom(seed: 25)
        let surfaces = (0..<whole.count).map { _ -> SIMD3<Double> in
            let colour = SIMD3(Double.random(in: 0...1, using: &random), Double.random(in: 0...1, using: &random),
                               Double.random(in: 0...1, using: &random))
            let light = toCamera * (colour * exp(Double.random(in: log(0.02)...log(8), using: &random)))
            return SIMD3(ArriConversion.blackmagicFilm(linear: light.x), ArriConversion.blackmagicFilm(linear: light.y),
                         ArriConversion.blackmagicFilm(linear: light.z))
        }
        func error(_ combined: Cube, _ colours: [SIMD3<Double>]) -> (mean: Double, most: Double, far: Double) {
            var sum = 0.0, most = 0.0, far = 0
            for input in colours {
                let two = rec709.sample(SIMD3<Float>(ArriConversion.logC(blackmagic: input)))
                let d = Double(simd_reduce_max(simd_abs(combined.sample(SIMD3<Float>(input)) - two))) * 255
                sum += d
                most = max(most, d)
                if d > 2 { far += 1 }
            }
            return (sum / Double(colours.count), most, Double(far) / Double(colours.count))
        }
        for points in [33, ArriConversion.points] {
            let combined = ArriConversion.combined(with: rec709, points: points)
            for (name, colours) in [("real surfaces", surfaces), ("the whole input cube", whole)] {
                let found = error(combined, colours)
                print(String(format: "ARRI cube of %d points, %@: mean %.3f, most %.2f of 255, %.3f%% over 2",
                             points, name, found.mean, found.most, found.far * 100))
            }
        }
        let used = error(ArriConversion.combined(with: rec709), surfaces)
        #expect(used.mean < 0.5)
        #expect(used.far < 0.01)
    }

    /// Core Image's colour cube gives what the table says, also between its points.
    @Test func thePictureGoesThroughTheLUTAsItsTableSays() async throws {
        let folder = try TemporaryFolder()
        let file = try cubeFile(in: folder, "curve.cube", size: 5) {
            SIMD3($0.x * $0.x, 1 - $0.y, $0.z * 0.5 + $0.x * 0.25)
        }
        let cube = try creativeCube(file)
        let clip = try await clip("log.mov", in: folder, metadata: logMetadata)
        var film = Film(rate: clip.rate, size: FrameSize(width: 64, height: 36))
        try film.apply(.append(clip, start: 0, count: 12))
        let composed = try await composition(for: film, looks: LookFiles(gen5: file, arriRec709: file))
        let generator = AVAssetImageGenerator(asset: composed.composition)
        generator.videoComposition = composed.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for frame in [0, 7, 11] {
            let image = try await generator.image(at: film.rate.time(ofFrame: frame)).image
            // Drawn into 8 bits in its own colour space, which changes no value.
            var pixel = [UInt8](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                        bytesPerRow: 4, space: image.colorSpace!,
                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                context.draw(image, in: CGRect(x: -32, y: -18, width: image.width, height: image.height))
            }
            let seen = SIMD3(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
            let recorded = TestClips.colour(frame)
            let table = cube.sample(SIMD3(Float(recorded.x), Float(recorded.y), Float(recorded.z)) / 255) * 255
            let off = SIMD3<Float>(Float(seen.x), Float(seen.y), Float(seen.z)) - table
            #expect(simd_reduce_max(simd_abs(off)) <= 3, "frame \(frame): \(seen) and \(table)")
        }
    }
}

@Test func aLUTOfYourOwnThatCannotBeUsedSaysWhatToDo() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lut-words-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func reason(_ file: URL) -> String {
        do { _ = try creativeCube(file); return "" } catch { return "\(error)" }
    }
    let gone = reason(folder.appendingPathComponent("gone.cube"))
    #expect(gone.contains("is missing. Choose the file again or remove the LUT."), "\(gone)")
    #expect(!gone.contains("Resolve"), "\(gone)")
    let movie = folder.appendingPathComponent("movie.cube")
    try Data([0xff, 0xfe, 0x00, 0xd8, 0x80]).write(to: movie)
    let binary = reason(movie)
    #expect(binary.hasSuffix("is not a text file, so it is no .cube LUT."), "\(binary)")
}
