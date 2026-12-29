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
    var codes = "\(e.domain) \(e.code)"
    if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError { codes += ", \(under.domain) \(under.code)" }
    return "\(text) (\(codes))"
}

/// What to say about a clip that does not open or play. A reason the app knows is shown as
/// it is. An error from the system names no cause a person can use, so it becomes the detail.
public func clipProblem(_ error: Error) -> (reason: String, detail: String?) {
    if let failure = error as? Failure { return (failure.description, nil) }
    return ("The file cannot be read and may be damaged or incomplete.", describe(error))
}
