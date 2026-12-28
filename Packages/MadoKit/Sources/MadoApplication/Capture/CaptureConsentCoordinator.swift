import Foundation

public enum CaptureConsentChoice: Sendable { case agree, decline, dismiss }
public enum CaptureConsentDecision: Sendable {
    case ready(CaptureTextRequest)
    case refused
}

/// Holds only the in-memory image while the one-time Capture notice is visible.
public struct CaptureConsentCoordinator: Sendable {
    public let preferences: any CloudRecognitionPreferencePort
    public let credentials: any CloudCredentialStore
    public let notice: any CaptureTextNoticePort
    public let now: @Sendable () -> Date
    public let continuousTime: @Sendable () -> TimeInterval
    public let present: @Sendable (UUID) async -> CaptureConsentChoice
    public let didChange: @Sendable () async -> Void
    public let isWithdrawn: @Sendable (UUID) -> Bool

    public init(preferences: any CloudRecognitionPreferencePort, credentials: any CloudCredentialStore,
                notice: any CaptureTextNoticePort, now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                present: @escaping @Sendable (UUID) async -> CaptureConsentChoice,
                didChange: @escaping @Sendable () async -> Void,
                isWithdrawn: @escaping @Sendable (UUID) -> Bool) {
        self.preferences = preferences; self.credentials = credentials; self.notice = notice
        self.now = now; self.continuousTime = continuousTime; self.present = present
        self.didChange = didChange; self.isWithdrawn = isWithdrawn
    }

    public func prepare(_ request: CaptureTextRequest) async -> CaptureConsentDecision {
        _ = await present(request.nonce)
        return .refused
    }
}
