import AVFoundation
import CoreImage
import Metal

/// One stretch of the film for the compositor: where the clip goes in the frame, and the LUTs
/// it goes through.
final class LookInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    // Each frame is drawn, also where two stretches show the same source frame.
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let track: CMPersistentTrackID
    let transform: CGAffineTransform
    let turned: Bool
    let cubes: [(size: Int, data: Data)]

    init(_ timeRange: CMTimeRange, track: CMPersistentTrackID, transform: CGAffineTransform,
         turned: Bool, cubes: [(size: Int, data: Data)]) {
        self.timeRange = timeRange
        self.track = track
        self.transform = transform
        self.turned = turned
        self.cubes = cubes
        requiredSourceTrackIDs = [NSNumber(value: track)]
    }
}

/// The one place colour is applied: the viewer and the export both draw a film with a look
/// through this (invariant I2). The decoded code values go into the LUT as they are, and the
/// result is tagged Rec.709; Core Image converts no colours.
final class LookCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        // More than 8 bits go into the LUT: it stretches the log picture.
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    private let queue = DispatchQueue(label: "look", qos: .userInteractive)
    private static let context: CIContext = {
        let options: [CIContextOption: Any] = [.workingColorSpace: NSNull(), .cacheIntermediates: false]
        guard let device = MTLCreateSystemDefaultDevice() else { return CIContext(options: options) }
        return CIContext(mtlDevice: device, options: options)
    }()

    func renderContextChanged(_ context: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? LookInstruction,
                      let source = request.sourceFrame(byTrackID: instruction.track),
                      let target = request.renderContext.newPixelBuffer()
                else { return request.finish(with: Failure("A frame of the film cannot be drawn.")) }
                var image = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
                let picture = image
                for cube in instruction.cubes {
                    image = image.applyingFilter("CIColorCube", parameters: [
                        "inputCubeDimension": cube.size, "inputCubeData": cube.data,
                    ])
                }
                // The filter also colours what lies outside the picture, and cropping does not
                // take that back: a LUT that lifts black would lift the bars. Keeping only what
                // lies inside the source's own alpha does.
                if !instruction.cubes.isEmpty {
                    image = image.applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": picture])
                }
                // The viewer's frames are smaller than the film's. Fitting scales and centres,
                // which is the same counted from the top or from the bottom.
                let frame = request.renderContext.videoComposition.renderSize
                let width = CVPixelBufferGetWidth(target), height = CVPixelBufferGetHeight(target)
                // The transform counts from the top, Core Image from the bottom. Scaling and
                // centring is the same either way; a turn is not, and is taken there and back.
                var transform = instruction.transform
                if instruction.turned {
                    func flip(_ height: CGFloat) -> CGAffineTransform {
                        CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
                    }
                    transform = flip(CGFloat(CVPixelBufferGetHeight(source))).concatenating(transform)
                        .concatenating(flip(frame.height))
                }
                let placed = image.transformed(by: transform.concatenating(
                    CGAffineTransform(scaleX: CGFloat(width) / frame.width, y: CGFloat(height) / frame.height)))
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                // The bars are black and do not go through the LUT.
                Self.context.render(placed.composited(over: CIImage(color: .black)).cropped(to: bounds),
                                    to: target, bounds: bounds, colorSpace: nil)
                for (key, value) in [
                    (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
                    (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
                    (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
                ] {
                    CVBufferSetAttachment(target, key, value, .shouldPropagate)
                }
                request.finish(withComposedVideoFrame: target)
            }
        }
    }
}
