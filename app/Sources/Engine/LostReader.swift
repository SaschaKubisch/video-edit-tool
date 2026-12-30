import AVFoundation
import os

/// Blackmagic's format reader runs in a process of its own. Opening a file just as the reader
/// of the last one is closed, that process sometimes turns the new connection away ("Peer
/// connection was rejected by the listener"), and the system reports -16504, a code no header
/// names. The next try connects. Measured on 30 December 2026: ticket 0029.
private let lostReader = -16504

func isLostReader(_ error: Error) -> Bool {
    var next: NSError? = error as NSError
    for _ in 0..<5 {
        guard let found = next else { return false }
        if found.domain == NSOSStatusErrorDomain, found.code == lostReader { return true }
        next = found.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
}

/// Runs `open` and, only when the reader turned the connection away, runs it once more. It
/// says so in the log. Every other error, and a second one of this kind, comes through.
func openingTwiceIfTurnedAway<Value>(_ file: String, _ open: () async throws -> Value) async throws -> Value {
    do {
        return try await open()
    } catch where isLostReader(error) {
        try Task.checkCancellation()
        let line = "The reader turned \(file) away, opening it once more: \(describe(error))"
        Logger(subsystem: "local.video-edit", category: "open").notice("\(line, privacy: .public)")
        FileHandle.standardError.write(Data((line + "\n").utf8))
        return try await open()
    }
}
