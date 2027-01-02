/// What the player says about its playing.
public enum PlayerState: Sendable { case paused, waiting, playing }

/// The one place that decides whether playback has stopped against the user's wish. It gets
/// the time and what is seen of the player, and says what to do; it knows no player.
///
/// The film is meant to play from `play` to `pause`. While it is, a film that shows no new
/// picture for a while is set going again from where it stands. After `tries` of that
/// without the film getting on, it is given up.
public struct StallWatch: Sendable {
    /// How the film stood.
    public enum Stop: String, Sendable { case paused, waiting, noPicture = "no new picture" }
    public enum Action: Equatable, Sendable {
        case none
        case goOn(Stop)
        case giveUp(Stop)
        /// The film has played to its end.
        case ended
    }

    /// Seconds without a new picture before something is done. A player that was paused from
    /// outside does not go on by itself; one that waits, or that says it plays, may.
    public static let paused = 0.5, waiting = 5.0, noPicture = 3.0
    /// Seconds the film gets after it was set going before it is done again.
    public static let again = 3.0
    public static let tries = 3
    /// A film that takes longer than this to be prepared or sought is treated as standing.
    public static let heldAtMost = 10.0

    public private(set) var wanted = false
    /// The time of the last new picture, or of the last reason to wait for one.
    private var since = 0.0
    private var tried = 0
    /// The frame the film stood on when it was last set going.
    private var stoodAt = 0
    private var heldSince: Double?

    public init() {}

    public mutating func play(at now: Double) {
        (wanted, since, tried, heldSince) = (true, now, 0, nil)
    }

    public mutating func pause() { wanted = false }

    /// The user went to another place: the film gets its time again, and its tries.
    public mutating func moved(at now: Double) { (since, tried, heldSince) = (now, 0, nil) }

    /// The film is being opened or sought, so no picture is due; true while that is a reason
    /// to leave it alone. Call it instead of `tick`.
    public mutating func hold(at now: Double) -> Bool {
        let from = heldSince ?? now
        heldSince = from
        guard now - from <= Self.heldAtMost else { return false }
        since = now
        return true
    }

    /// `picture` is the film frame of a picture that is new since the last call, `position`
    /// the frame the player's clock stands on, and `second` the frames of one second.
    public mutating func tick(at now: Double, _ state: PlayerState, picture: Int?, position: Int,
                              second: Int, atEnd: Bool = false) -> Action {
        guard wanted else { return .none }
        if atEnd {
            wanted = false
            return .ended
        }
        if let picture {
            // The picture that comes with setting the film going is not yet getting on.
            if picture >= stoodAt + second { tried = 0 }
            if state == .playing { since = now }
        }
        var limit = switch state {
        case .paused: Self.paused
        case .waiting: Self.waiting
        case .playing: Self.noPicture
        }
        if tried > 0 { limit = max(limit, Self.again) }
        guard now - since >= limit else { return .none }
        let stop: Stop = state == .paused ? .paused : state == .waiting ? .waiting : .noPicture
        guard tried < Self.tries else {
            wanted = false
            return .giveUp(stop)
        }
        tried += 1
        (since, stoodAt) = (now, position)
        return .goOn(stop)
    }
}
