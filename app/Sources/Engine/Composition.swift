import AVFoundation

/// What plays in the viewer and what an export writes: one composition (invariant I2).
public struct FilmComposition: @unchecked Sendable {
    /// Immutable copies; safe to hand between tasks.
    public let composition: AVComposition
    /// Only when a clip's size or frame rate differs from the film's, or it has a look: it
    /// puts each clip into the frame and gives a picture for every frame of the film.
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

/// What the composition takes from one clip's file.
struct ClipSource: @unchecked Sendable {
    let asset: AVURLAsset
    let picture: AVAssetTrack
    let range: CMTimeRange
    let upright: Upright
    /// The camera sound and its time range, when it was asked for and there is one.
    let sound: (track: AVAssetTrack, range: CMTimeRange)?
}

typealias ClipLoader = @Sendable (URL, _ withSound: Bool) async throws -> ClipSource

@Sendable func loadClipSource(_ url: URL, withSound: Bool) async throws -> ClipSource {
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    guard let picture = try await asset.loadTracks(withMediaType: .video).first else {
        throw Failure("\(url.lastPathComponent) has no video.")
    }
    let (range, natural, preferred) = try await picture.load(.timeRange, .naturalSize, .preferredTransform)
    let upright = Upright(of: natural, turned: preferred)
    var sound: (AVAssetTrack, CMTimeRange)?
    if withSound, let track = try await asset.loadTracks(withMediaType: .audio).first {
        sound = (track, try await track.load(.timeRange))
    }
    return ClipSource(asset: asset, picture: picture, range: range, upright: upright, sound: sound)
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
    // One sound track for each number of channels. A track takes the channels of what is put
    // into it first: one channel after two was heard on the left only, and what came after one
    // channel lost all but its first.
    var audio: [UInt32: AVMutableCompositionTrack] = [:]
    /// Where each segment lies, how its picture goes into the frame, and whether the film's
    /// frames and the clip's pictures are out of step.
    var fits: [(CMTimeRange, CGAffineTransform, turned: Bool, outOfStep: Bool)] = []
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
        let (picture, range) = (clip.picture, clip.range)
        let size = clip.upright.size, turned = !clip.upright.transform.isIdentity
        let at = film.rate.time(ofFrame: frames)
        let source = CMTimeRange(start: range.start + film.rate.time(ofFrame: segment.start),
                                 duration: film.rate.time(ofFrame: segment.count))
        try video.insertTimeRange(source, of: picture, at: at)

        func soundTrack(for source: AVAssetTrack) async throws -> AVMutableCompositionTrack? {
            let format = try await source.load(.formatDescriptions).first
            let channels = format?.audioStreamBasicDescription?.mChannelsPerFrame ?? 0
            audio[channels] = audio[channels]
                ?? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            return audio[channels]
        }
        if let used {
            // The recording takes the place of the camera sound.
            let wanted = CMTimeRange(start: film.rate.time(ofFrame: segment.start), duration: source.duration)
            if let piece = try await recordingPiece(used, for: wanted, of: segment.clip, bytes: film.sounds.bytes[used.recording]) {
                let placed = onSamples(piece.range, at: at + piece.delay)
                try await soundTrack(for: piece.track)?.insertTimeRange(placed.source, of: piece.track, at: placed.at)
                withExtendedLifetime(piece.asset) {}
            }
        } else if let sound = clip.sound {
            let available = CMTimeRangeGetIntersection(source, otherRange: sound.range)
            if available.duration.seconds > 0 {
                let placed = onSamples(available, at: at + (available.start - source.start))
                try await soundTrack(for: sound.track)?.insertTimeRange(placed.source, of: sound.track, at: placed.at)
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
        // A phone's pictures are not quite at its own rate either: in steps of 19, 20 and 21
        // six hundredths of a second, some come after their frame. Blackmagic RAW has one
        // step, which it may name rounded.
        let (shortest, average) = try await picture.load(.minFrameDuration, .nominalFrameRate)
        let own = segment.clip.rate
        let uneven = url.pathExtension.lowercased() != "braw"
            && (shortest != own.time(ofFrame: 1) || abs(Double(average) - own.perSecond) > own.perSecond * 0.0001)
        let outOfStep = own != film.rate || segment.clip.variable || uneven
        needsFit = needsFit || size != frame || turned || outOfStep
        // The picture is turned upright first and then put into the frame.
        let transform = clip.upright.transform.concatenating(framingTransform(size, in: film.size, segment.framing))
        fits.append((CMTimeRange(start: at, duration: source.duration), transform, turned, outOfStep))
        frames += segment.count
    }
    // The last sound's nearest sample may lie after the last picture, by less than a sample.
    let end = film.rate.time(ofFrame: frames)
    for track in audio.values where track.timeRange.end > end {
        track.removeTimeRange(CMTimeRange(start: end, end: track.timeRange.end))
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
            LookInstruction(fit.0, track: video.trackID, transform: fit.1, turned: fit.turned, cubes: cubes)
        }
        fitting = (result.copy() as! AVVideoComposition)
    } else if needsFit {
        let result = AVMutableVideoComposition()
        result.renderSize = CGSize(width: film.size.width, height: film.size.height)
        result.frameDuration = film.rate.time(ofFrame: 1)
        result.instructions = fits.map { range, transform, _, outOfStep in
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
            layer.setTransform(transform, at: range.start)
            if outOfStep {
                // A reader hands out no picture for a film frame that shows the same source
                // picture as the frame before it. A ramp has every frame of the film drawn;
                // one that stands still does not count, so it moves a ten-thousandth of a
                // pixel. A ramp of the opacity left green bars.
                layer.setTransformRamp(fromStart: transform,
                                       toEnd: transform.concatenating(CGAffineTransform(translationX: 0.0001, y: 0)),
                                       timeRange: range)
            }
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

/// The rate the sound is placed and exported at.
let sampleRate: CMTimeScale = 48000

/// A time as the nearest sample.
func nearestSample(_ time: CMTime) -> CMTime {
    CMTimeConvertScale(time, timescale: sampleRate, method: .roundHalfAwayFromZero)
}

/// A stretch of sound and where it goes, both on whole samples. At 29.97 a film frame begins
/// between two samples, and so may the stretch of the clip: what is rounded is the distance
/// between the two, so that the sound is at most half a sample from its place.
private func onSamples(_ source: CMTimeRange, at: CMTime) -> (source: CMTimeRange, at: CMTime) {
    let shift = nearestSample(at - source.start)
    let start = nearestSample(at), end = nearestSample(at + source.duration)
    return (CMTimeRange(start: start - shift, end: end - shift), start)
}
