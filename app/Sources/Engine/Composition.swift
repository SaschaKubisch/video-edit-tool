import AVFoundation

/// What plays in the viewer and what an export writes: one composition (invariant I2).
public struct FilmComposition: @unchecked Sendable {
    /// Immutable copies; safe to hand between tasks.
    public let composition: AVComposition
    /// Only when a clip's size differs from the film's: it fits each clip into the frame.
    public let videoComposition: AVVideoComposition?
    public let duration: CMTime

    /// The composition for a viewer of `view` pixels: the same tracks and instructions,
    /// rendered no larger than the viewer shows them.
    @MainActor public func playerItem(fitting view: CGSize? = nil) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition(fitting: view)
        return item
    }

    public func videoComposition(fitting view: CGSize?) -> AVVideoComposition? {
        guard let videoComposition, let view, view.width > 0, view.height > 0 else { return videoComposition }
        let frame = videoComposition.renderSize
        let scale = min(1, view.width / frame.width, view.height / frame.height)
        let scaled = videoComposition.mutableCopy() as! AVMutableVideoComposition
        scaled.renderScale = Float(scale)
        return scaled
    }
}

/// How a clip of another size than the film goes into the frame. It fills the frame, with
/// what is over cut off equally on both sides, when the clip has the shape 256:135 (4096 x
/// 2160) and the film is 16:9 (3840 x 2160): the full height is kept. Every other clip is
/// shown whole, with black bars; that includes 4096 x 1720, as the owner decided, and the
/// shapes no decision covers yet (3440 x 1440, upright clips, 16:9 in a 4096 x 2160 film).
func fills(width: Int, height: Int, in frame: FrameSize) -> Bool {
    width * 135 == height * 256 && frame.width * 9 == frame.height * 16
}

/// What the composition takes from one clip's file.
struct ClipSource: @unchecked Sendable {
    let asset: AVURLAsset
    let picture: AVAssetTrack
    let range: CMTimeRange
    let size: CGSize
    /// The camera sound and its time range, when it was asked for and there is one.
    let sound: (track: AVAssetTrack, range: CMTimeRange)?
}

typealias ClipLoader = @Sendable (URL, _ withSound: Bool) async throws -> ClipSource

@Sendable func loadClipSource(_ url: URL, withSound: Bool) async throws -> ClipSource {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let picture = try await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("\(url.lastPathComponent) has no video.")
    }
    let (range, size) = try await picture.load(.timeRange, .naturalSize)
    var sound: (AVAssetTrack, CMTimeRange)?
    if withSound, let track = try await asset.loadTracks(withMediaType: .audio).first {
        sound = (track, try await track.load(.timeRange))
    }
    return ClipSource(asset: asset, picture: picture, range: range, size: size, sound: sound)
}

/// Builds the composition of a film. The clips are only read.
public func composition(for film: Film, looks: LookFiles = .installed) async throws -> FilmComposition {
    try await composition(for: film, looks: looks, load: loadClipSource)
}

func composition(for film: Film, looks: LookFiles = .installed, load: ClipLoader) async throws -> FilmComposition {
    guard !film.segments.isEmpty else { throw Failure("The film has no clips.") }
    let composition = AVMutableComposition()
    guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw Failure("Cannot add a video track.") }
    var audio: AVMutableCompositionTrack?
    var fits: [(CMTimeRange, CGAffineTransform)] = []
    var needsFit = false
    var frames = 0
    /// The LUTs of each segment; none for a clip that is shown as recorded.
    var graded: [[(size: Int, data: Data)]] = []
    var luts: [(size: Int, data: Data)]?
    var kinds: [URL: Gamma.Kind] = [:]

    for segment in film.segments {
        let used = film.sounds.used(for: segment.clip.url)
        let url = segment.clip.url
        // The file is asked only where the user has not said.
        let ask = film.colour.chosen[url] == nil && kinds[url] == nil
        let (clip, said) = try await openingTwiceIfTurnedAway(segment.clip.name) {
            let clip = try await load(url, used == nil)
            // Through the asset that is open: a second open is sometimes turned away.
            let said = ask ? try await gamma(of: clip.asset).kind : nil
            return (clip, said)
        }
        if let said { kinds[url] = said }
        let (picture, range, size) = (clip.picture, clip.range, clip.size)
        let at = film.rate.time(ofFrame: frames)
        let source = CMTimeRange(start: range.start + film.rate.time(ofFrame: segment.start),
                                 duration: film.rate.time(ofFrame: segment.count))
        try video.insertTimeRange(source, of: picture, at: at)

        func soundTrack() -> AVMutableCompositionTrack? {
            audio = audio ?? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            return audio
        }
        if let used {
            // The recording takes the place of the camera sound.
            let wanted = CMTimeRange(start: film.rate.time(ofFrame: segment.start), duration: source.duration)
            if let piece = try await recordingPiece(used, for: wanted, of: segment.clip, bytes: film.sounds.bytes[used.recording]) {
                try soundTrack()?.insertTimeRange(piece.range, of: piece.track, at: at + piece.delay)
                withExtendedLifetime(piece.asset) {}
            }
        } else if let sound = clip.sound {
            let available = CMTimeRangeGetIntersection(source, otherRange: sound.range)
            if available.duration.seconds > 0 {
                try soundTrack()?.insertTimeRange(available, of: sound.track, at: at + (available.start - source.start))
            }
        }
        // A track does not keep its asset alive.
        withExtendedLifetime(clip.asset) {}

        if film.colour.looks(for: url, gamma: kinds[url] ?? .unknown) {
            luts = try luts ?? looks.cubes(for: film.colour).map { ($0.size, $0.data) }
            graded.append(luts!)
        } else {
            graded.append([])
        }

        let frame = CGSize(width: film.size.width, height: film.size.height)
        needsFit = needsFit || size != frame
        let across = frame.width / size.width, down = frame.height / size.height
        let fill = fills(width: Int(size.width), height: Int(size.height), in: film.size)
        let scale = fill ? max(across, down) : min(across, down)
        let transform = CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(
            translationX: (frame.width - size.width * scale) / 2, y: (frame.height - size.height * scale) / 2))
        fits.append((CMTimeRange(start: at, duration: source.duration), transform))
        frames += segment.count
    }

    var fitting: AVVideoComposition?
    if luts != nil {
        // A composition has one compositor, so every segment goes through it.
        let result = AVMutableVideoComposition()
        result.renderSize = CGSize(width: film.size.width, height: film.size.height)
        result.frameDuration = film.rate.time(ofFrame: 1)
        result.customVideoCompositorClass = LookCompositor.self
        result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        result.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        result.instructions = zip(fits, graded).map { fit, cubes in
            LookInstruction(fit.0, track: video.trackID, transform: fit.1, cubes: cubes)
        }
        fitting = (result.copy() as! AVVideoComposition)
    } else if needsFit {
        let result = AVMutableVideoComposition()
        result.renderSize = CGSize(width: film.size.width, height: film.size.height)
        result.frameDuration = film.rate.time(ofFrame: 1)
        result.instructions = fits.map { range, transform in
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(transform, at: range.start)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = range
            instruction.layerInstructions = [layer]
            return instruction
        }
        fitting = (result.copy() as! AVVideoComposition)
    }
    return FilmComposition(composition: composition.copy() as! AVComposition, videoComposition: fitting,
                           duration: film.rate.time(ofFrame: frames))
}
