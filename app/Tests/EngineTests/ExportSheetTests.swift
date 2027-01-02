import Foundation
import Testing
import TestClips
@testable import Engine
@testable import EditorApp

/// What the export sheet reads on each redraw, with the rule it asks counted.
@MainActor private final class Sheet {
    let model = AppModel()
    let export: ExportModel
    let out: TemporaryFolder
    private(set) var asked = 0
    private let clips: TemporaryFolder

    init() async throws {
        clips = try TemporaryFolder()
        out = try TemporaryFolder()
        let clip = try await generated(clips, "a.mov", width: 160, height: 90)
        model.useForCheck(try Film.adding(clip, to: nil))
        export = ExportModel(model: model)
        export.folder = out.url
        export.name = "film"
        let rule = export.rule
        export.rule = { [unowned self] in
            asked += 1
            return rule($0, $1, $2)
        }
    }

    /// One evaluation of the sheet's body: the reason twice and the target's file twice.
    func redraw() -> String? {
        _ = export.replaces
        _ = export.refused
        _ = export.replaces
        return export.refused
    }
}

struct ExportSheetTests {
    @MainActor @Test func manyRedrawsAskTheFoldersOnce() async throws {
        let sheet = try await Sheet()
        for _ in 0..<20 { #expect(sheet.redraw() == nil) }
        #expect(sheet.asked == 1)
    }

    /// Each thing the answer depends on, and the button never goes by an answer to an earlier question.
    @MainActor @Test func aChangeAsksAnew() async throws {
        let sheet = try await Sheet()
        _ = sheet.redraw()
        sheet.export.name = "other"
        _ = sheet.redraw()
        #expect(sheet.asked == 2)

        var film = try #require(sheet.model.film)
        try film.apply(.setSize(FrameSize(width: 4096, height: 2160)))
        sheet.model.useForCheck(film)
        _ = sheet.redraw()
        #expect(sheet.asked == 3)

        let originals = try TemporaryFolder()
        try Data().write(to: originals.url.appendingPathComponent("take.braw"))
        sheet.export.folder = originals.url
        #expect(sheet.redraw()?.contains("holds original recordings") == true)
        #expect(sheet.asked == 4)
    }

    @MainActor @Test func theEndOfAnExportAsksAnew() async throws {
        let sheet = try await Sheet()
        _ = sheet.redraw()
        sheet.export.start()
        while sheet.export.running { try await Task.sleep(for: .milliseconds(20)) }
        let before = sheet.asked
        for _ in 0..<5 { _ = sheet.redraw() }
        #expect(sheet.asked == before + 1)
        #expect(sheet.export.replaces)
    }

    /// Invariant I1: a stored yes lets nothing be written beside originals that came after it.
    @MainActor @Test func originalsThatAppearAfterTheAnswerAreRefusedAtStart() async throws {
        let sheet = try await Sheet()
        #expect(sheet.redraw() == nil)
        try Data().write(to: sheet.out.url.appendingPathComponent("late.braw"))

        sheet.export.start()

        #expect(!sheet.export.running && sheet.export.state == .ready, "\(sheet.export.state)")
        #expect(sheet.redraw()?.contains("holds original recordings") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: sheet.out.url.path) == ["late.braw"])
    }
}
