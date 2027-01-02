import AVFoundation
import os

/// An export that shows no progress for this many seconds is ended.
public let exportStallLimit = 60.0

/// How long a stopped export gets to come back before it is answered without it.
private let grace = 5.0

/// What the watching of one export knows: when something last moved, the readers to cancel,
/// and what to do when the work does not come back.
final class ExportWatch: @unchecked Sendable {
    typealias Instant = SuspendingClock.Instant
    /// The time all of the watching measures by. It stands still while the Mac sleeps, so
    /// that a lid closed over a healthy export does not count as standing.
    let now: @Sendable () -> Instant
    private struct Held { weak var reader: AVAssetReader? }
    private let lock = NSLock()
    private var last: Instant
    private var readers: [Held] = []
    private var abandonments: [@Sendable () -> Void] = []

    init(now: @escaping @Sendable () -> Instant = { SuspendingClock().now }) {
        self.now = now
        last = now()
    }

    /// A picture or sound buffer was read or written.
    func beat() { lock.withLock { last = now() } }

    var quiet: Double { lock.withLock { (now() - last) / .seconds(1) } }

    func reading(_ reader: AVAssetReader) {
        lock.withLock {
            readers.removeAll { $0.reader == nil }
            readers.append(Held(reader: reader))
        }
    }

    func onAbandon(_ body: @escaping @Sendable () -> Void) { lock.withLock { abandonments.append(body) } }

    /// Cancels every reader, to get a `copyNextSampleBuffer` that waits to return. Apple's
    /// header asks not to do this while one reads; it is done only when the export has stood
    /// still for the whole limit or was told to stop. Each on a thread of its own: should a
    /// cancel wait too, nothing else waits with it.
    func cancelReaders() {
        for held in lock.withLock({ readers }) {
            guard let reader = held.reader else { continue }
            nonisolated(unsafe) let one = reader
            Thread.detachNewThread { one.cancelReading() }
        }
    }

    fileprivate func abandon() {
        for body in lock.withLock({ abandonments }) { body() }
    }
}

/// The first answer of the work or of the watching, whichever comes first.
private final class Answer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Value, Error>?
    private var waiting: CheckedContinuation<Value, Error>?

    var given: Bool { lock.withLock { result != nil } }

    func give(_ new: Result<Value, Error>) {
        let continuation: CheckedContinuation<Value, Error>? = lock.withLock {
            guard result == nil else { return nil }
            result = new
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: new)
    }

    func value() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<Value, Error>? = lock.withLock {
                if result == nil { waiting = continuation }
                return result
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}

/// Runs `work` under `watch`. When nothing moves for `limit` seconds, the work is cancelled,
/// its readers too, and the caller gets the failure that says so, whether the work comes back
/// or not. Cancelling the caller's task ends it for the caller in the same way.
func watched<Value: Sendable>(
    _ watch: ExportWatch, limit: Double, _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let answer = Answer<Value>()
    let stalled = OSAllocatedUnfairLock(initialState: false)
    let told = OSAllocatedUnfairLock<ExportWatch.Instant?>(initialState: nil)
    let failure = Failure("The export made no progress for \(Int(limit.rounded())) seconds and was stopped, "
        + "and no film was written. Start the export again.")
    let patience = min(grace, limit)
    watch.beat()
    let task = Task {
        do {
            answer.give(.success(try await work()))
        } catch {
            answer.give(.failure(stalled.withLock { $0 } ? failure : error))
        }
    }
    let watching = Task.detached {
        var broken: ExportWatch.Instant?
        var cancelled = false
        while !answer.given {
            try? await Task.sleep(for: .seconds(min(0.25, limit / 10)), clock: .suspending)
            let now = watch.now(), stop = told.withLock { $0 }
            if broken == nil, stop == nil, watch.quiet > limit {
                stalled.withLock { $0 = true }
                broken = now
                task.cancel()
                watch.cancelReaders()
            } else if broken == nil, let stop, now - stop > .seconds(patience), !cancelled {
                cancelled = true
                watch.cancelReaders()
            }
            let late = broken.map { now - $0 > .seconds(patience) } ?? false
            let deaf = stop.map { now - $0 > .seconds(2 * patience) } ?? false
            if late || deaf, !answer.given {
                watch.abandon()
                answer.give(.failure(late ? failure : CancellationError()))
            }
        }
    }
    defer { watching.cancel() }
    return try await withTaskCancellationHandler {
        try await answer.value()
    } onCancel: {
        told.withLock { $0 = $0 ?? watch.now() }
        task.cancel()
    }
}
