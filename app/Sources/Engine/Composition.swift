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

    /// Sets the item's picture to the size of `view`, unless the player is playing it: a player
    /// that gets another size while it plays stops, prepares again and goes on, and the picture
    /// stands for most of a second. The caller asks again once it has stopped.
    @MainActor public func refit(_ item: AVPlayerItem, of player: AVPlayer, to view: CGSize?) {
        guard player.rate == 0 else { return }
        let fitted = videoComposition(fitting: view)
        if item.videoComposition?.renderScale != fitted?.renderScale { item.videoComposition = fitted }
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
    /// One picture track for Blackmagic RAW and one for everything else. On one track for
    /// both, an H.264 piece that began between two key frames, after a camera clip, stood still
    /// in the viewer, and the export wrote the camera's last picture in its place.
    var videos: [Bool: AVMutableCompositionTrack] = [:]
    /// The track of each segment.
    var pictured: [CMPersistentTrackID] = []
    /// What each segment sounds from, for the scenes below.
    var heard: [(asset: AVURLAsset?, source: SoundSource)?] = []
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
        let braw = url.pathExtension.lowercased() == "braw"
        guard let video = videos[braw] ?? composition.addMutableTrack(withMediaType: .video,
                                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure("Cannot add a video track.") }
        videos[braw] = video
        try video.insertTimeRange(source, of: picture, at: at)
        pictured.append(video.trackID)

        // A scene takes its sound as one: what follows on in the same file needs nothing here.
        if continues(film, heard.count) {
            let before = heard[heard.count - 1]
            heard.append(before)
        } else if let used {
            // The recording takes the place of the camera sound.
            let (recording, track, whole) = try await recordingSource(used, of: segment.clip,
                                                                      bytes: film.sounds.bytes[used.recording])
            let from = whole.start + film.rate.time(ofFrame: segment.start)
                + CMTime(seconds: used.offset, preferredTimescale: 96000)
            heard.append((recording, try await SoundSource(track, of: used.recording, range: whole, from: from)))
        } else if let sound = clip.sound {
            heard.append((clip.asset, try await SoundSource(sound.track, of: url, range: sound.range, from: source.start)))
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
        // A phone's pictures are not quite at its own rate either: in steps of 19, 20 and 21
        // six hundredths of a second, some come after their frame. Blackmagic RAW has one
        // step, which it may name rounded.
        let (shortest, average) = try await picture.load(.minFrameDuration, .nominalFrameRate)
        let own = segment.clip.rate
        let uneven = !braw
            && (shortest != own.time(ofFrame: 1) || abs(Double(average) - own.perSecond) > own.perSecond * 0.0001)
        let outOfStep = own != film.rate || segment.clip.variable || uneven
        // Without instructions only one of several picture tracks would be shown.
        needsFit = needsFit || size != frame || turned || outOfStep || videos.count > 1
        // The picture is turned upright first and then put into the frame.
        let transform = clip.upright.transform.concatenating(framingTransform(size, in: film.size, segment.framing))
        fits.append((CMTimeRange(start: at, duration: source.duration), transform, turned, outOfStep))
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
        result.instructions = fits.indices.map { index in
            let fit = fits[index]
            return LookInstruction(fit.0, track: pictured[index], transform: fit.1, turned: fit.turned,
                                   cubes: graded[index])
        }
        fitting = (result.copy() as! AVVideoComposition)
    } else if needsFit {
        let result = AVMutableVideoComposition()
        result.renderSize = CGSize(width: film.size.width, height: film.size.height)
        result.frameDuration = film.rate.time(ofFrame: 1)
        result.instructions = zip(fits, pictured).map { fit, track in
            let (range, transform, _, outOfStep) = fit
            let layer = AVMutableVideoCompositionLayerInstruction()
            layer.trackID = track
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
    let plan = try insertSound(of: film, from: heard.map { $0?.source }, into: composition)
    // A track does not keep its asset alive.
    withExtendedLifetime(heard) {}
    return FilmComposition(composition: composition.copy() as! AVComposition, videoComposition: fitting,
                           duration: film.rate.time(ofFrame: frames), sound: plan)
}

/// The sound a segment plays: its track, and in the file's own exact times the track's range
/// and the time that belongs to the segment's first picture. A `Double` does not hold the
/// times of 29.97 frames, and a sample can then round to the wrong side.
private struct SoundSource {
    let track: AVAssetTrack
    /// Codec, rate, channels and sample type.
    let format: String
    let range: CMTimeRange
    let from: CMTime
    /// The same for the plan and the meter.
    let scene: SceneSound

    init(_ track: AVAssetTrack, of url: URL, range: CMTimeRange, from: CMTime) async throws {
        (self.track, self.range, self.from) = (track, range, from)
        let stream = try await track.load(.formatDescriptions).first?.audioStreamBasicDescription
        format = stream.map {
            "\($0.mFormatID) \($0.mSampleRate) \($0.mChannelsPerFrame) \($0.mBitsPerChannel) \($0.mFormatFlags)"
        } ?? ""
        scene = SceneSound(url: url, material: range.start.seconds...max(range.end, range.start).seconds,
                           start: from.seconds)
    }
}

/// Whether the segment at `index` goes on where the one before it stops, in the same file.
private func continues(_ film: Film, _ index: Int) -> Bool {
    index > 0 && film.continues(film.segments[index].id)
}

/// Puts each scene's sound on the composition, with what it gives to its crossfades.
///
/// A composition track for each sound format, and a second one of it where two such scenes
/// sound at once. A track takes the channels of what is put into it first: one channel after
/// two was heard on the left only, and what came after one channel lost all but its first.
/// And a player with a tap on a track of two formats (a .braw's PCM, then a phone's AAC)
/// stopped moving after a cut or a jump: time stood still at rate 1, with nothing waiting.
private func insertSound(of film: Film, from heard: [SoundSource?],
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
                                crossfade: segment.crossfade ?? film.levels.crossfade, sound: heard[index]?.scene))
            firsts.append(index)
        }
        frames += segment.count
    }
    var plan = SoundPlan(scenes: scenes, total: sample(ofFrame: frames), levels: film.levels)

    var tracks: [AVMutableCompositionTrack] = []
    var held: [(overlap: Int, format: String)] = []
    let rate = CMTimeScale(soundRate)
    for (number, run) in plan.runs.enumerated() {
        let index = firsts[number]
        // No track until its sound is put on one.
        plan.runs[number].track = -1
        guard let source = heard[index], run.file(from: run.start, to: run.end) != nil else { continue }
        // The scene's first frame, less the head in samples.
        let frame = film.rate.time(ofFrame: film.placements[index].start)
        let wanted = CMTimeRange(start: source.from - CMTime(value: run.head, timescale: rate),
                                 end: source.from + CMTime(value: run.to - run.from + run.tail, timescale: rate))
        let range = CMTimeRangeGetIntersection(wanted, otherRange: source.range)
        guard range.duration.seconds > 0 else { continue }
        let at = frame - CMTime(value: run.head, timescale: rate) + (range.start - wanted.start)
        let place = held.firstIndex { $0 == (run.track, source.format) } ?? held.count
        if place == held.count {
            guard let made = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure("Cannot add a sound track.") }
            tracks.append(made)
            held.append((run.track, source.format))
        }
        let placed = onSamples(range, at: CMTimeMaximum(at, .zero))
        try tracks[place].insertTimeRange(placed.source, of: source.track, at: placed.at)
        plan.runs[number].track = place
    }
    // The last sound's nearest sample may lie after the last picture, by less than a sample.
    let end = film.rate.time(ofFrame: frames)
    for track in tracks where track.timeRange.end > end {
        track.removeTimeRange(CMTimeRange(start: end, end: track.timeRange.end))
    }
    plan.tracks = tracks.map(\.trackID)
    return plan
}

/// The rate the sound is placed and exported at.
let sampleRate = CMTimeScale(soundRate)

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
