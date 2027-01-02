import Testing
@testable import Engine

/// A film at 25 frames a second, watched every quarter second.
private struct Watching {
    var watch = StallWatch()
    var now = 0.0
    var frame = 0

    init() { watch.play(at: 0) }

    /// The film gets on for `seconds`.
    mutating func plays(_ seconds: Double) -> [StallWatch.Action] {
        run(seconds) { film in
            film.frame += 6
            return (.playing, film.frame)
        }
    }

    /// The film shows nothing new for `seconds`.
    mutating func stands(_ seconds: Double, _ state: PlayerState) -> [StallWatch.Action] {
        run(seconds) { _ in (state, nil) }
    }

    private mutating func run(_ seconds: Double, _ seen: (inout Watching) -> (PlayerState, Int?)) -> [StallWatch.Action] {
        var done: [StallWatch.Action] = []
        for _ in 0..<Int(seconds * 4) {
            now += 0.25
            let (state, picture) = seen(&self)
            let action = watch.tick(at: now, state, picture: picture, position: frame, second: 25)
            if action != .none { done.append(action) }
        }
        return done
    }
}

struct StallWatchTests {
    @Test(arguments: [(PlayerState.paused, StallWatch.Stop.paused), (.waiting, .waiting), (.playing, .noPicture)])
    func aFilmThatStandsIsSetGoingAgain(state: PlayerState, stop: StallWatch.Stop) {
        var film = Watching()
        #expect(film.plays(4).isEmpty)

        #expect(film.stands(6, state).first == .goOn(stop))
    }

    @Test func aShortHoldIsLeftAlone() {
        var film = Watching()
        _ = film.plays(4)

        #expect(film.stands(2, .playing).isEmpty)
        #expect(film.plays(1).isEmpty)
        #expect(film.stands(4, .waiting).isEmpty)
        #expect(film.plays(4).isEmpty)
    }

    @Test func aFilmThatCannotGoOnIsGivenUp() {
        var film = Watching()
        _ = film.plays(4)

        let done = film.stands(30, .paused)

        #expect(done == [.goOn(.paused), .goOn(.paused), .goOn(.paused), .giveUp(.paused)])
        #expect(!film.watch.wanted)
    }

    @Test func aFilmThatGotOnStartsToCountAnew() {
        var film = Watching()
        for _ in 0..<5 {
            _ = film.plays(4)
            #expect(film.stands(1, .paused) == [.goOn(.paused)])
        }
    }

    /// Each try brings one picture and the film stands again.
    @Test func onePictureAfterATryIsNotGettingOn() {
        var film = Watching()
        _ = film.plays(4)
        var done: [StallWatch.Action] = []
        for _ in 0..<5 {
            done += film.stands(3.5, .playing)
            _ = film.watch.tick(at: film.now, .playing, picture: film.frame, position: film.frame, second: 25)
        }

        #expect(done.last == .giveUp(.noPicture))
    }
}
