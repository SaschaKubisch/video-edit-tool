import AVFoundation
import QuartzCore

/// Plays the cut with AVPlayer, without a window, and counts the frames it delivers.
@MainActor
public func playHeadless(_ cut: Cut) async throws -> String {
    let item = AVPlayerItem(asset: cut.composition)
    item.videoComposition = cut.videoComposition
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    item.add(output)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.play()
    var frames = Set<Int64>()
    let clock = ContinuousClock()
    let start = clock.now
    let limit = Duration.seconds(cut.duration.seconds + 10)
    while player.currentTime() < cut.duration - cut.frameDuration {
        if let error = item.error { throw error }
        if clock.now - start > limit { throw Failure("playback stalled at \(player.currentTime().seconds) s") }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        var shown = CMTime.zero
        if output.hasNewPixelBuffer(forItemTime: time),
           output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: &shown) != nil {
            frames.insert(Int64((shown.seconds / cut.frameDuration.seconds).rounded()))
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    player.pause()
    let elapsed = (clock.now - start) / .seconds(1)
    return String(format: "played %.3f s of cut in %.3f s, %d of %d frames delivered", cut.duration.seconds, elapsed, frames.count, cut.frameCount)
}
