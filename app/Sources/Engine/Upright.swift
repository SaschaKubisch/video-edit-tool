import CoreGraphics

/// How the stored picture of a track is turned into the one that is seen, as its file says
/// (`preferredTransform`; a phone writes it instead of turning its pixels). This is the one
/// place that reads it: a clip's width and height are those of the upright picture, and the
/// composition turns the picture before the framing.
struct Upright {
    /// From the stored picture to the upright one, whose top left corner is at zero.
    let transform: CGAffineTransform
    let size: CGSize

    /// A transform that is not a turn by a quarter, such as a mirroring or a slant, is
    /// applied as it is, and the size is that of the box around the result.
    init(of natural: CGSize, turned preferred: CGAffineTransform) {
        let box = CGRect(origin: .zero, size: natural).applying(preferred)
        guard box.width >= 1, box.height >= 1 else {
            (transform, size) = (.identity, natural)
            return
        }
        transform = preferred.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
        size = CGSize(width: box.width.rounded(), height: box.height.rounded())
    }
}
