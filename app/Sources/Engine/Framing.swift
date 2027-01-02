import CoreGraphics

/// How the picture of a clip on the timeline goes into a film frame of another size. This
/// file is the one place that says it; the composition and the window ask here.
///
/// - As it is, with nothing chosen: nothing is enlarged. A picture larger than the frame is
///   reduced until all of it is seen, a smaller one keeps its own size, and what is left is
///   black. One exception, decided by the owner: a picture of the shape 256:135 (4096 x
///   2160) in a 16:9 film fills the frame where that enlarges nothing, with its sides cut
///   equally. So 4096 x 1720 is reduced and shown whole, and 3440 x 1440 in 3840 x 2160 has
///   black on all four sides.
/// - Fit: all of the picture, as large as the frame takes it, enlarged where it is small.
/// - Fill: the frame is covered, and what is over is cut equally on both sides.
public enum Framing: String, CaseIterable, Sendable {
    case asIs, fit, fill
}

/// The shape and film of the exception above.
func fills(width: Int, height: Int, in frame: FrameSize) -> Bool {
    width * 135 == height * 256 && frame.width * 9 == frame.height * 16
}

/// The factor by which a picture of `width` x `height` is drawn into the frame.
public func framingScale(width: Int, height: Int, in frame: FrameSize, _ framing: Framing) -> Double {
    let across = Double(frame.width) / Double(width), down = Double(frame.height) / Double(height)
    switch framing {
    case .fit: return min(across, down)
    case .fill: return max(across, down)
    case .asIs:
        let cover = max(across, down)
        return fills(width: width, height: height, in: frame) && cover <= 1 ? cover : min(1, across, down)
    }
}

/// The picture scaled and centred in the frame.
func framingTransform(_ size: CGSize, in frame: FrameSize, _ framing: Framing) -> CGAffineTransform {
    let scale = framingScale(width: Int(size.width), height: Int(size.height), in: frame, framing)
    var x = (Double(frame.width) - size.width * scale) / 2, y = (Double(frame.height) - size.height * scale) / 2
    // A picture at its own size lies on whole pixels, or small text would be blurred.
    if scale == 1 { (x, y) = (x.rounded(), y.rounded()) }
    return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: x, y: y))
}
