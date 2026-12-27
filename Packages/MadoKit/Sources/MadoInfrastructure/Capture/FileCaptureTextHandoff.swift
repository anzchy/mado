import Foundation
import MadoApplication

/// App Group storage for a single Capture Text request and reply.
public final class FileCaptureTextHandoff: CaptureTextHandoffPort, @unchecked Sendable {
    public init(directory: URL, log: @escaping @Sendable (String) -> Void = { _ in }) {}
    public static func shared(fileManager: FileManager = .default) -> FileCaptureTextHandoff? { nil }
    public func writeRequest(_ request: CaptureTextRequest) -> Bool { false }
    public func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest? { nil }
    public func withdraw(_ nonce: UUID, now: Date) {}
    public func isWithdrawn(_ nonce: UUID) -> Bool { false }
    public func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool { false }
    public func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply? { nil }
    public func sweep(now: Date) {}
    public func clearOnHelperLaunch() {}
}
