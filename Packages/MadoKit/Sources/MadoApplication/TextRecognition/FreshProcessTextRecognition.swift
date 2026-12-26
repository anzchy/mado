import Foundation

/// Where a fresh-process retry stopped (#1107).
public enum FreshProcessStage: String, Sendable, Equatable {
    /// No fresh process took the request.
    case connect
    /// The process took the request but gave no text.
    case recognise
    /// The reply could not be read.
    case reply
    /// The time limit ran out.
    case timeout
}

/// Why a fresh-process retry gave no text. Carries no text, image data, size or path.
public enum FreshProcessReason: Sendable, Equatable {
    case unavailable
    case rejected
    case interrupted
    case cancelled
    case invalidImage
    case recognitionFailed(domain: String, code: Int)
    case undecodable
    case timedOut
}

public struct FreshProcessFailure: Error, Sendable, Equatable {
    public let stage: FreshProcessStage
    public let reason: FreshProcessReason
    public init(stage: FreshProcessStage, reason: FreshProcessReason) {
        self.stage = stage; self.reason = reason
    }
}

/// Recognises one image in a process that has never recognised before (#1107, ADR-0024).
public protocol FreshProcessTextRecognising: Sendable {
    func recogniseLines(_ image: Data) async throws(FreshProcessFailure) -> [TextRecognitionLine]
}

/// The public log lines of On-device Recognition (#1107): never text, image data, size, path or file name.
public enum OnDeviceRecognitionLog {
    public static func inProcessFailed(domain: String, code: Int) -> String { "" }
    public static var retrySucceeded: String { "" }
    public static var retryCancelled: String { "" }
    public static func retryFailed(_ failure: FreshProcessFailure) -> String { "" }
}

/// On-device Recognition that, when the running process's recogniser fails, recognises the same image once in a fresh
/// process (#1107). The in-process path runs first and is unchanged.
public struct FreshProcessRetryingTextRecognition: OnDeviceTextRecognitionProviding {
    public init(inProcess: any OnDeviceTextRecognitionProviding, freshProcess: any FreshProcessTextRecognising,
                timeout: Duration = .seconds(30),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                log: @escaping @Sendable (String) -> Void) {}

    public func recognise(_ image: Data) async throws(TextRecognitionError) -> String {
        throw .recognitionFailed(domain: "stub", code: -1)
    }

    public func recogniseLines(_ image: Data) async throws(TextRecognitionError) -> [TextRecognitionLine] {
        throw .recognitionFailed(domain: "stub", code: -1)
    }
}
