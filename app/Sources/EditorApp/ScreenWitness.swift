import AppKit
import ScreenCaptureKit

/// A second witness for the playback measurement: captures the picture area of the window
/// from the screen and notes when its content changes. It keeps a number per picture,
/// never the picture, so nothing of the footage leaves the app.
final class ScreenWitness: NSObject, SCStreamOutput, @unchecked Sendable {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "witness")
    private var changes: [Double] = []
    private var last: [UInt8] = []
    private(set) var captures = 0

    @MainActor
    func start(window: NSWindow, picture: NSView) async throws {
        // The view's place in the window, counted from the window's top left as the capture does.
        let inside = picture.convert(picture.bounds, to: nil)
        let area = CGRect(x: inside.minX, y: window.frame.height - inside.maxY, width: inside.width, height: inside.height)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let found = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw CocoaError(.featureUnsupported)
        }
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = area
        configuration.width = 320
        configuration.height = max(Int(320 * area.height / area.width), 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 8
        configuration.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: found),
                              configuration: configuration, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let buffer = sample.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let displayed = attachments.first?[.displayTime] as? UInt64 else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return }
        let width = CVPixelBufferGetWidth(buffer) * 4, height = CVPixelBufferGetHeight(buffer)
        let row = CVPixelBufferGetBytesPerRow(buffer)
        captures += 1
        // Whole rows at a time: a loop over single bytes is slow enough in a debug build to miss pictures.
        let same = last.count == width * height && last.withUnsafeBytes { kept in
            (0..<height).allSatisfy { memcmp(kept.baseAddress! + $0 * width, base + $0 * row, width) == 0 }
        }
        guard !same else { return }
        if last.count != width * height { last = [UInt8](repeating: 0, count: width * height) }
        last.withUnsafeMutableBytes { kept in
            for y in 0..<height { memcpy(kept.baseAddress! + y * width, base + y * row, width) }
        }
        changes.append(CMClockMakeHostTimeFromSystemUnits(displayed).seconds)
    }

    /// The times, on the Mac's host clock, at which a new picture was on the screen.
    func stop() async -> [Double] {
        try? await stream?.stopCapture()
        stream = nil
        return queue.sync { changes }
    }
}
