import AVFoundation

/// For the playback measurement only: two clips on top of each other, the upper one half
/// opaque, so that both are decoded for every frame. The film has no such edit yet.
public func overlapComposition(
    _ lower: Clip, _ upper: Clip, upperStart: Int = 0, frames: Int, size: FrameSize
) async throws -> FilmComposition {
    let composition = AVMutableComposition()
    let rate = lower.rate
    let length = rate.time(ofFrame: frames)
    let frame = CGSize(width: size.width, height: size.height)
    var layers: [AVMutableVideoCompositionLayerInstruction] = []
    for (clip, start) in [(upper, upperStart), (lower, 0)] {
        let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let picture = try await asset.loadTracks(withMediaType: .video).first,
              let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure("\(clip.name) has no video.") }
        let (range, natural) = try await picture.load(.timeRange, .naturalSize)
        let source = CMTimeRange(start: range.start + rate.time(ofFrame: start), duration: length)
        try video.insertTimeRange(source, of: picture, at: .zero)
        if let sound = try await asset.loadTracks(withMediaType: .audio).first,
           let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try audio.insertTimeRange(source, of: sound, at: .zero)
        }
        let scale = min(frame.width / natural.width, frame.height / natural.height)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        layer.setTransform(CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: (frame.width - natural.width * scale) / 2,
            y: (frame.height - natural.height * scale) / 2)), at: .zero)
        if layers.isEmpty { layer.setOpacity(0.5, at: .zero) }
        layers.append(layer)
    }
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: length)
    instruction.layerInstructions = layers
    let video = AVMutableVideoComposition()
    video.renderSize = frame
    video.frameDuration = rate.time(ofFrame: 1)
    video.instructions = [instruction]
    return FilmComposition(composition: composition.copy() as! AVComposition,
                           videoComposition: (video.copy() as! AVVideoComposition), duration: length, sound: SoundPlan())
}
