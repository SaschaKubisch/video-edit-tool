import AVFoundation

/// What plays in the viewer and what an export writes: one composition (invariant I2).
public struct FilmComposition: @unchecked Sendable {
    /// Immutable copies; safe to hand between tasks.
    public let composition: AVComposition
    /// Only when a clip's size or frame rate differs from the film's, or it has a look: it
    /// puts each clip into the frame and gives a picture for every frame of the film.
    public let videoComposition: AVVideoComposition?
    public let duration: CMTime
    /// Where each scene's sound lies on the composition's sound tracks, and its ramps.
    public let sound: SoundPlan

    /// The composition for a viewer of `view` pixels: the same tracks and instructions,
    /// rendered no larger than the viewer shows them.
    @MainActor public func playerItem(fitting view: CGSize? = nil, mix: SoundMix? = nil) -> AVPlayerItem {
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = videoComposition(fitting: view)
        item.audioMix = audioMix(mix ?? .unity(sound.runs.count))
        return item
    }

    /// Puts other gains on an item of this composition, while it plays too.
    @MainActor public func apply(_ mix: SoundMix, to item: AVPlayerItem) { item.audioMix = audioMix(mix) }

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
    /// What each segment sounds from, for the scenes below.
    var heard: [(asset: AVURLAsset?, track: AVAssetTrack, sound: SceneSound)?] = []
    /// Where each segment lies, how its picture goes into the frame, and whether the film's
    /// frames and the clip's pictures are out of step.
    var fits: [(CMTimeRange, CGAffineTransform, outOfStep: Bool)] = []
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

        // A scene takes its sound as one: what follows on in the same file needs nothing here.
        if continues(film, heard.count) {
            let before = heard[heard.count - 1]
            heard.append(before)
        } else if let used {
            // The recording takes the place of the camera sound.
            let (recording, track, whole) = try await recordingSource(used, of: segment.clip,
                                                                      bytes: film.sounds.bytes[used.recording])
            let from = whole.start.seconds + film.rate.time(ofFrame: segment.start).seconds + used.offset
            heard.append((recording, track, SceneSound(url: used.recording, material: seconds(whole), start: from)))
        } else if let sound = clip.sound {
            heard.append((clip.asset, sound.track,
                          SceneSound(url: url, material: seconds(sound.range), start: source.start.seconds)))
        } else {
            heard.append(nil)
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
        let outOfStep = segment.clip.rate != film.rate || segment.clip.variable
        needsFit = needsFit || size != frame || outOfStep
        fits.append((CMTimeRange(start: at, duration: source.duration),
                     framingTransform(size, in: film.size, segment.framing), outOfStep))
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
        result.instructions = fits.map { range, transform, outOfStep in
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
    let plan = try insertSound(of: film, from: heard.map { $0.map { ($0.track, $0.sound) } }, into: composition)
    // A track does not keep its asset alive.
    withExtendedLifetime(heard) {}
    return FilmComposition(composition: composition.copy() as! AVComposition, videoComposition: fitting,
                           duration: film.rate.time(ofFrame: frames), sound: plan)
}

private func seconds(_ range: CMTimeRange) -> ClosedRange<Double> { range.start.seconds...max(range.end, range.start).seconds }

/// Whether the segment at `index` goes on where the one before it stops, in the same file.
private func continues(_ film: Film, _ index: Int) -> Bool {
    index > 0 && film.continues(film.segments[index].id)
}

/// Puts each scene's sound on the composition, with what it gives to its crossfades, on a
/// second track where two sound at once.
private func insertSound(of film: Film, from heard: [(track: AVAssetTrack, sound: SceneSound)?],
                         into composition: AVMutableComposition) throws -> SoundPlan {
    func sample(ofFrame frame: Int) -> Int64 {
        CMTimeConvertScale(film.rate.time(ofFrame: frame), timescale: CMTimeScale(soundRate),
                           method: .roundHalfAwayFromZero).value
    }
    var scenes: [Scene] = [], firsts: [Int] = []
    var frames = 0
    for (index, segment) in film.segments.enumerated() {
        let end = sample(ofFrame: frames + segment.count)
        if continues(film, index), let last = scenes.last {
            scenes[scenes.count - 1] = Scene(segments: last.segments + [segment.id], from: last.from, to: end,
                                             crossfade: last.crossfade, sound: last.sound)
        } else {
            scenes.append(Scene(segments: [segment.id], from: sample(ofFrame: frames), to: end,
                                crossfade: segment.crossfade ?? film.levels.crossfade, sound: heard[index]?.sound))
            firsts.append(index)
        }
        frames += segment.count
    }
    var plan = SoundPlan(scenes: scenes, total: sample(ofFrame: frames), levels: film.levels)

    var tracks: [AVMutableCompositionTrack] = []
    let rate = CMTimeScale(soundRate)
    for (number, run) in plan.runs.enumerated() {
        let index = firsts[number]
        guard let (track, sound) = heard[index], let file = run.file(from: run.start, to: run.end) else { continue }
        while tracks.count <= run.track {
            guard let made = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure("Cannot add a sound track.") }
            tracks.append(made)
        }
        // Exact where the times are: the scene's first frame, less the head in samples.
        let scene = CMTime(seconds: sound.start, preferredTimescale: 96000)
        let frame = film.rate.time(ofFrame: film.placements[index].start)
        let wanted = CMTimeRange(start: scene - CMTime(value: run.head, timescale: rate),
                                 end: scene + CMTime(value: run.to - run.from + run.tail, timescale: rate))
        let material = CMTimeRange(start: CMTime(seconds: file.lowerBound, preferredTimescale: 96000),
                                   end: CMTime(seconds: file.upperBound, preferredTimescale: 96000))
        let range = CMTimeRangeGetIntersection(wanted, otherRange: material)
        guard range.duration.seconds > 0 else { continue }
        let at = frame - CMTime(value: run.head, timescale: rate) + (range.start - wanted.start)
        try tracks[run.track].insertTimeRange(range, of: track, at: CMTimeMaximum(at, .zero))
    }
    plan.tracks = tracks.map(\.trackID)
    return plan
}
