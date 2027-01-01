import Foundation
import Testing
@testable import Engine
@testable import FilmDocuments

/// A clip that no file stands behind: edits only need its length and rate.
func clipOnPaper(_ name: String, frames: Int, rate: FrameRate = FrameRate(25, 1)) -> Clip {
    Clip(url: URL(fileURLWithPath: "/nowhere/\(name)"), frameCount: frames, rate: rate, width: 3840, height: 2160,
         hasAudio: true, bytes: Int64(frames) * 1000)
}

/// Trim, split, move and delete: the operations the window uses and the agent will use.
struct EditTests {
    let a = clipOnPaper("a.mov", frames: 100), b = clipOnPaper("b.mov", frames: 50)

    /// a (frames 10 to 70 of the clip), then b whole: ids 1 and 2.
    private func film() throws -> Film {
        var film = Film(rate: a.rate)
        try film.apply(.append(a, start: 10, count: 60))
        try film.apply(.append(b, start: 0, count: 50))
        return film
    }

    private func pieces(_ film: Film) -> [String] {
        film.segments.map { "\($0.id):\($0.clip.name) \($0.start)+\($0.count)" }
    }

    private func refused(_ edit: FilmEdit, saying words: String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        var changed = try film()
        do {
            try changed.apply(edit)
            Issue.record("the edit was taken: \(pieces(changed))", sourceLocation: sourceLocation)
        } catch {
            #expect(describe(error).contains(words), "\(describe(error))", sourceLocation: sourceLocation)
        }
        #expect(try changed == film(), "a refused edit leaves the film unchanged", sourceLocation: sourceLocation)
    }

    @Test func everySegmentHasItsOwnNumber() throws {
        var film = try film()
        try film.apply(.append(a, start: 10, count: 60))
        #expect(film.segments.map(\.id) == [1, 2, 3], "two segments of the same clip are told apart")
    }

    @Test func trimSetsTheStretchOfTheClipAndTheRestClosesUp() throws {
        var film = try film()
        try film.apply(.trim(1, start: 20, count: 30))
        #expect(pieces(film) == ["1:a.mov 20+30", "2:b.mov 0+50"])
        #expect(film.placements.map(\.start) == [0, 30])
        #expect(film.frameCount == 80)
        // Out again, to the whole of the material.
        try film.apply(.trim(1, start: 0, count: 100))
        #expect(pieces(film) == ["1:a.mov 0+100", "2:b.mov 0+50"])
    }

    @Test func aClipNeverEndsBeforeItStartsOrBeyondItsMaterial() throws {
        try refused(.trim(1, start: 10, count: 0), saying: "at least one frame")
        try refused(.trim(1, start: 10, count: -5), saying: "at least one frame")
        try refused(.trim(1, start: -1, count: 10), saying: "outside a.mov")
        try refused(.trim(1, start: 41, count: 60), saying: "outside a.mov")
        try refused(.trim(1, start: 100, count: 1), saying: "outside a.mov")
        try refused(.trim(1, start: 0, count: Int.max), saying: "outside a.mov")
        try refused(.trim(1, start: Int.max, count: 1), saying: "outside a.mov")
        try refused(.trim(9, start: 0, count: 1), saying: "no clip number 9")
        var film = try film()
        try film.apply(.trim(1, start: 99, count: 1))
        #expect(pieces(film).first == "1:a.mov 99+1")
    }

    @Test func splitCutsBeforeTheFilmFrameAndTheFirstPartKeepsTheNumber() throws {
        var film = try film()
        try film.apply(.split(2, at: 75))
        #expect(pieces(film) == ["1:a.mov 10+60", "2:b.mov 0+15", "3:b.mov 15+35"])
        #expect(film.frameCount == 110)
        // The smallest parts there are.
        try film.apply(.split(1, at: 1))
        try film.apply(.split(4, at: 59))
        #expect(pieces(film).prefix(3) == ["1:a.mov 10+1", "4:a.mov 11+58", "5:a.mov 69+1"])
        try refused(.split(1, at: 0), saying: "cannot be split")
        try refused(.split(1, at: 60), saying: "cannot be split")
        try refused(.split(2, at: 60), saying: "cannot be split")
        try refused(.split(2, at: -3), saying: "cannot be split")
        try refused(.split(9, at: 5), saying: "no clip number 9")
    }

    @Test func moveReordersByNumber() throws {
        var film = try film()
        try film.apply(.split(1, at: 30))
        #expect(film.segments.map(\.id) == [1, 3, 2])
        try film.apply(.move(2, before: 1))
        #expect(film.segments.map(\.id) == [2, 1, 3])
        try film.apply(.move(2, before: nil))
        #expect(film.segments.map(\.id) == [1, 3, 2])
        // Where it already is: nothing changes.
        let before = film
        try film.apply(.move(3, before: 2))
        try film.apply(.move(3, before: 3))
        try film.apply(.move(2, before: nil))
        #expect(film == before)
        try refused(.move(9, before: 1), saying: "no clip number 9")
        try refused(.move(1, before: 9), saying: "no clip number 9")
    }

    @Test func deleteClosesTheGapAndANumberIsNotUsedAgain() throws {
        var film = try film()
        try film.apply(.delete(1))
        #expect(pieces(film) == ["2:b.mov 0+50"])
        #expect(film.placements.map(\.start) == [0])
        try film.apply(.delete(2))
        #expect(film.segments.isEmpty && film.frameCount == 0)
        try film.apply(.append(a, start: 0, count: 5))
        #expect(film.segments.map(\.id) == [3])
        try refused(.delete(9), saying: "no clip number 9")
    }

    @Test func aFilmThatWasEmptiedTakesTheRateOfTheNextClip() throws {
        let other = clipOnPaper("c.mov", frames: 30, rate: FrameRate(30000, 1001))
        var film = try film()
        #expect(throws: (any Error).self) { try film.apply(.setRate(other.rate)) }
        try film.apply(.delete(1))
        try film.apply(.delete(2))
        let again = try Film.adding(other, to: film)
        #expect(again.rate == other.rate && again.segments.map(\.id) == [3])
        #expect(again.size == film.size)
    }

    @Test func theSoundOfAClipStaysWithItsSegments() throws {
        var film = try film()
        try film.apply(.sound(.matched([a.url: SoundMatch(recording: URL(fileURLWithPath: "/nowhere/a.wav"),
                                                           measured: .seconds(1), certainty: 1)])))
        let sounds = film.sounds
        try film.apply(.split(1, at: 30))
        try film.apply(.delete(1))
        #expect(film.sounds == sounds)
    }

    // MARK: - The file

    @Test func theNumbersSurviveSavingAndOpening() throws {
        var film = try film()
        try film.apply(.split(1, at: 30))
        try film.apply(.move(2, before: 1))
        let opened = try #require(try FilmFile.film(from: FilmFile.data(for: film)))
        #expect(opened == film)
        #expect(opened.segments.map(\.id) == [2, 1, 3])

        // The last number was deleted: it is still not given out again.
        try film.apply(.delete(3))
        var again = try #require(try FilmFile.film(from: FilmFile.data(for: film)))
        #expect(again == film)
        try again.apply(.split(1, at: again.placements[1].start + 1))
        #expect(again.segments.map(\.id).sorted() == [1, 2, 4])

        try film.apply(.delete(1))
        try film.apply(.delete(2))
        #expect(try FilmFile.film(from: FilmFile.data(for: film)) == film, "a film without clips keeps its numbers")
    }

    private func json(_ film: Film) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: FilmFile.data(for: film)) as? [String: Any])
    }

    @Test func aFilmSavedBeforeSegmentsHadNumbersStillOpens() throws {
        var file = try json(try film())
        var segments = try #require(file["segments"] as? [[String: Any]])
        for index in segments.indices { segments[index]["id"] = nil }
        file["segments"] = segments
        #expect(file["nextSegment"] == nil, "only written when it cannot be worked out")
        let old = try JSONSerialization.data(withJSONObject: file)
        #expect(try FilmFile.film(from: old) == film())
    }

    @Test(arguments: ["twice", "some", "zero", "next"])
    func numbersThatCannotBeRightAreRefused(how: String) throws {
        var file = try json(try film())
        var segments = try #require(file["segments"] as? [[String: Any]])
        switch how {
        case "twice": segments[1]["id"] = 1
        case "some": segments[1]["id"] = nil
        case "zero": segments[1]["id"] = 0
        default: file["nextSegment"] = 2
        }
        file["segments"] = segments
        let data = try JSONSerialization.data(withJSONObject: file)
        #expect(throws: (any Error).self) { try FilmFile.film(from: data) }
    }

    // MARK: - What the window works out from a drag, a snap and an edit

    @Test func aFrameSnapsToTheNearestTargetWithinReach() {
        #expect(snapped(48, to: [0, 50, 60], within: 5) == 50)
        #expect(snapped(56, to: [0, 50, 60], within: 5) == 60)
        #expect(snapped(40, to: [0, 50, 60], within: 5) == 40)
        #expect(snapped(48, to: [], within: 5) == 48)
        #expect(snapped(50, to: [50], within: 0) == 50)
    }

    @Test func draggingAnEdgeStopsAtTheMaterialAndSnaps() throws {
        let film = try film()  // a 10+60 at 0, b 0+50 at 60
        func drag(_ id: Int, _ edge: ClipEdge, _ delta: Int, playhead: Int = 45, reach: Int = 3) -> [Int] {
            let targets = film.snapTargets(dragging: id, playhead: playhead)
            guard let trim = film.trimmed(id, edge, by: delta, snapTo: targets, within: reach) else { return [] }
            return [trim.start, trim.count]
        }
        #expect(drag(1, .end, -13) == [10, 45], "the end snaps to the playhead at 45")
        #expect(drag(1, .end, -20) == [10, 40])
        #expect(drag(1, .end, 500) == [10, 90], "not beyond the material")
        #expect(drag(1, .end, -500) == [10, 1], "never without a frame")
        #expect(drag(1, .start, -500) == [0, 70])
        #expect(drag(1, .start, 500) == [69, 1])
        #expect(drag(1, .start, 43) == [55, 15], "the start snaps to the playhead")
        #expect(drag(1, .start, 43, reach: 0) == [53, 17], "no snapping")
        #expect(drag(2, .start, 2, playhead: 90) == [0, 50], "the start snaps back to the edge of the clip before")
        #expect(drag(9, .end, 1) == [])
    }

    @Test func aDraggedClipGoesBeforeTheFirstClipWhoseMiddleIsAhead() throws {
        var film = try film()
        try film.apply(.split(2, at: 85))  // 1: 0..<60, 2: 60..<85, 3: 85..<110
        #expect(film.dropTarget(dragging: 3, at: 0) == 1)
        #expect(film.dropTarget(dragging: 3, at: 40) == 2)
        #expect(film.dropTarget(dragging: 1, at: 80) == 3)
        #expect(film.dropTarget(dragging: 1, at: 200) == nil)
        #expect(film.dropTarget(dragging: 2, at: 70) == 3, "where it is")
    }

    @Test func afterAnEditThePlayheadStaysOnItsPicture() throws {
        let old = try film()
        func follow(_ frame: Int, _ edit: FilmEdit) throws -> Int {
            var new = old
            try new.apply(edit)
            return new.frame(following: old, at: frame)
        }
        #expect(try follow(75, .split(2, at: 75)) == 75)
        #expect(try follow(75, .delete(1)) == 15, "the picture moved with its clip")
        #expect(try follow(30, .delete(1)) == 0, "the picture is gone: where what followed begins")
        #expect(try follow(75, .delete(2)) == 59, "nothing follows: the last frame")
        #expect(try follow(30, .trim(1, start: 20, count: 60)) == 20)
        #expect(try follow(5, .trim(1, start: 20, count: 60)) == 0, "trimmed away: the clip's new first frame")
        #expect(try follow(50, .trim(1, start: 10, count: 20)) == 19, "trimmed away: the clip's new last frame")
        #expect(try follow(70, .trim(1, start: 10, count: 20)) == 30)
        #expect(try follow(20, .move(1, before: nil)) == 70)
        var empty = old
        try empty.apply(.delete(1))
        try empty.apply(.delete(2))
        #expect(empty.frame(following: old, at: 30) == 0)
    }
}
