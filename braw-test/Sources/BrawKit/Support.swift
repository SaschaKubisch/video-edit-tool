import AVFoundation
import MediaToolbox
import VideoToolbox

public struct Failure: Error, CustomStringConvertible, LocalizedError {
    public let description: String
    public var errorDescription: String? { description }
    public init(_ description: String) { self.description = description }
}

/// Opt in to Media Extension format readers and video decoders. Call before opening any file.
public func registerProfessionalFormats() {
    MTRegisterProfessionalVideoWorkflowFormatReaders()
    VTRegisterProfessionalVideoWorkflowVideoDecoders()
}

public func fourCC(_ code: FourCharCode) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xff) }
    return String(bytes: bytes, encoding: .macOSRoman) ?? String(code)
}

public func describe(_ error: Error) -> String {
    let e = error as NSError
    if error is Failure { return "\(error)" }
    var text = "\(e.domain) \(e.code): \(e.localizedDescription)"
    if let reason = e.localizedFailureReason { text += " (\(reason))" }
    if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError { text += " [underlying \(under.domain) \(under.code)]" }
    return text
}
