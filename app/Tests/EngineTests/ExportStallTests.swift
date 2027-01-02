import AVFoundation
import Testing
import TestClips
import os
@testable import Engine

/// A compositor that takes each request and never answers: the system's reader then waits in
/// `copyNextSampleBuffer`, as it did on a busy Mac (ticket 0032).
final class StandingCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? =
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] =
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA]]
    /// Kept, so that no request is dropped unanswered.
    private static let held = OSAllocatedUnfairLock(uncheckedState: [AVAsynchronousVideoCompositionRequest]())

    func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}
    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        Self.held.withLockUnchecked { $0.append(request) }
    }
}

/// What an export did within a time, without waiting for one that never ends.
private enum Ended: Sendable { case finished, failed(String), cancelled, not }

private func ending(within seconds: Double, cancelAfter: Double? = nil,
                    _ export: @escaping @Sendable () async throws -> Void) async throws -> Ended {
    let result = OSAllocatedUnfairLock<Ended>(initialState: .not)
    let task = Task {
        do {
            try await export()
            result.withLock { $0 = .finished }
        } catch is CancellationError {
            result.withLock { $0 = .cancelled }
        } catch {
            let message = describe(error)
            result.withLock { $0 = .failed(message) }
        }
    }
    let start = ContinuousClock.now
    var cancelled = false
    while ContinuousClock.now - start < .seconds(seconds) {
        if case .not = result.withLock({ $0 }) {} else { break }
        if let cancelAfter, !cancelled, ContinuousClock.now - start > .seconds(cancelAfter) {
            cancelled = true
            task.cancel()
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    return result.withLock { $0 }
}

extension OneAtATime {
struct ExportStallTests {
    init() { registerProfessionalFormats() }

    private func film(_ folder: TemporaryFolder, frames: Int = 48) async throws -> Film {
        try Film.preview(of: try await generated(folder, "a.mov", width: 160, height: 90, frames: frames))
    }

    private let message = "The export made no progress for 5 seconds and was stopped, and no film was written. "
        + "Start the export again."

    /// What the watching relies on to free the reader. Apple's header asks not to cancel a
    /// reader while it reads, so this is measured, not promised.
    @Test func cancellingFromAnotherThreadBringsAStandingReadBack() async throws {
        let clips = try TemporaryFolder()
        var film = try await film(clips)
        try film.apply(.setSize(FrameSize(width: 1280, height: 720)))
        let composed = try await composition(for: film)
        let standing = try #require(composed.videoComposition).mutableCopy() as! AVMutableVideoComposition
        standing.customVideoCompositorClass = StandingCompositor.self
        let reader = try AVAssetReader(asset: composed.composition)
        let tracks = try await composed.composition.loadTracks(withMediaType: .video)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: tracks, videoSettings: nil)
        output.videoComposition = standing
        reader.add(output)
        #expect(reader.startReading())
        let back = OSAllocatedUnfairLock(initialState: false)
        nonisolated(unsafe) let read = (reader, output)
        Thread.detachNewThread {
            _ = read.1.copyNextSampleBuffer()
            back.withLock { $0 = true }
        }
        try await Task.sleep(for: .seconds(3))
        #expect(!back.withLock { $0 }, "the read did not stand")

        Thread.detachNewThread { read.0.cancelReading() }

        for _ in 0..<200 where !back.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(100)) }
        #expect(back.withLock { $0 } && reader.status == .cancelled, "\(reader.status.rawValue)")
    }

    @Test func anExportWhoseReaderStandsStillEndsAndLeavesNoFile() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await film(clips)
        let target = out.url.appendingPathComponent("film.mp4")

        let ended = try await ending(within: 40) {
            try await export(film, to: target, stallLimit: 5, compositor: StandingCompositor.self)
        }

        guard case .failed(let reason) = ended else { Issue.record("\(ended)"); return }
        #expect(reason == message)
        #expect(try tree(out.url).isEmpty)
    }

    /// The case where cancelling the reader does not bring the reading back: the export ends
    /// for its caller all the same.
    @Test func anExportThatCannotBeBroughtBackEndsForItsCaller() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await film(clips)
        let target = out.url.appendingPathComponent("film.mp4")
        let hold = DispatchSemaphore(value: 0)
        defer { hold.signal() }

        let ended = try await ending(within: 40) {
            try await export(film, to: target, stallLimit: 5, leavingOut: { frame, _ in
                if frame == 10 { hold.wait(); hold.signal() }
                return false
            })
        }

        guard case .failed(let reason) = ended else { Issue.record("\(ended)"); return }
        #expect(reason == message)
        #expect(try tree(out.url).isEmpty)
    }

    @Test func aCancelledExportThatStandsStillEndsAsCancelled() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await film(clips)
        let target = out.url.appendingPathComponent("film.mp4")

        let ended = try await ending(within: 40, cancelAfter: 2) {
            try await export(film, to: target, compositor: StandingCompositor.self)
        }

        guard case .cancelled = ended else { Issue.record("\(ended)"); return }
        #expect(try tree(out.url).isEmpty)
    }

    /// 48 frames at 5 a second take several times the limit, and each one is progress.
    @Test func aSlowExportThatMovesIsFinished() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await film(clips)
        let target = out.url.appendingPathComponent("film.mp4")
        let start = ContinuousClock.now

        try await export(film, to: target, stallLimit: 3, leavingOut: { _, _ in
            Thread.sleep(forTimeInterval: 0.2)
            return false
        })

        #expect(ContinuousClock.now - start > .seconds(9))
        #expect(try await Written(target).frames == 48)
    }

    /// A second read of left-out frames takes several times the limit, and moves.
    @Test func aSlowSecondReadIsProgressToo() async throws {
        let clips = try TemporaryFolder(), out = try TemporaryFolder()
        let film = try await film(clips)
        let target = out.url.appendingPathComponent("film.mp4")

        try await export(film, to: target, stallLimit: 3, leavingOut: { frame, again in
            if again { Thread.sleep(forTimeInterval: 0.2) }
            return !again && (1..<31).contains(frame)
        })

        #expect(try await Written(target).frames == 48)
    }

    @Test func measuringTheSoundIsProgress() async throws {
        let clips = try TemporaryFolder()
        // A film on the timeline: its sound is brought to a loudness, so it is measured.
        let film = try Film.adding(try await generated(clips, "a.mov", width: 160, height: 90, sound: [0.5]), to: nil)
        let composed = try await composition(for: film)
        let watch = ExportWatch()
        try await Task.sleep(for: .seconds(3))

        let meter = SoundMeter()
        try await meter.measure(composed.sound, watch: watch, progress: nil)
        #expect(await meter.slicesRead > 0)

        #expect(watch.quiet < 2.9)
    }

    /// A lid closed over a healthy export is not an export that stands.
    @Test func theWatchingDoesNotCountSleep() {
        #expect(ExportWatch.Instant.self == SuspendingClock.Instant.self)
    }

    /// The limit is counted on the watch's clock and on no other: while it stands, as it does
    /// while the Mac sleeps, nothing is ended however long that takes.
    @Test func theLimitIsCountedOnTheWatchsClock() async throws {
        let start = ExportWatch().now()
        let passed = OSAllocatedUnfairLock(initialState: Duration.zero)
        let watch = ExportWatch(now: { start.advanced(by: passed.withLock { $0 }) })

        let answer = try await watched(watch, limit: 1) {
            try await Task.sleep(for: .seconds(3))
            return 7
        }
        #expect(answer == 7)

        let advancing = Task {
            try await Task.sleep(for: .seconds(1))
            passed.withLock { $0 = .seconds(2) }
        }
        do {
            try await watched(watch, limit: 1) { try await Task.sleep(for: .seconds(30)) }
            Issue.record("not ended")
        } catch {
            #expect(describe(error).contains("no progress"), "\(describe(error))")
        }
        try await advancing.value
    }
}
}
