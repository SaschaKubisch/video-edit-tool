import AVFoundation
import MediaToolbox
import VideoToolbox

/// An error with a sentence a person can read.
public struct Failure: Error, CustomStringConvertible, LocalizedError {
    public let description: String
    public var errorDescription: String? { description }
    public init(_ description: String) { self.description = description }
}

/// Opt in to Media Extension format readers and video decoders (Blackmagic RAW
/// ships as one). Call before opening any file.
public func registerProfessionalFormats() {
    MTRegisterProfessionalVideoWorkflowFormatReaders()
    VTRegisterProfessionalVideoWorkflowVideoDecoders()
}

/// The error in words, with the codes that identify it.
public func describe(_ error: Error) -> String {
    if let failure = error as? Failure { return failure.description }
    let e = error as NSError
    var text = e.localizedDescription
    if let reason = e.localizedFailureReason {
        if !text.hasSuffix(".") { text += "." }
        text += " \(reason)"
    }
    var codes: [String] = []
    var next: NSError? = e
    while let error = next, codes.count < 5 {
        codes.append("\(error.domain) \(error.code)")
        next = error.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return "\(text) (\(codes.joined(separator: ", ")))"
}

/// What to say about a clip that does not open or play. A reason the app knows is shown as
/// it is. An error from the system names no cause a person can use, so it becomes the detail.
/// A file that was read before is not said to be damaged: the system also fails to open
/// sound files.
public func clipProblem(_ error: Error, readBefore: Bool = false) -> (reason: String, detail: String?) {
    if let failure = error as? Failure { return (failure.description, nil) }
    return (readBefore ? "The file was read before but did not open this time."
                : "The file cannot be read and may be damaged or incomplete.", describe(error))
}
