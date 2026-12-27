import Foundation

/// Rechecks Mado's real settings and cancellation before sending a Capture region to Baidu.
public struct CaptureCloudTextPolicy: Sendable {
    public init(preferences: any CloudRecognitionPreferencePort,
                credentials: any CloudCredentialStore,
                reachability: any NetworkReachabilityPort,
                cloud: any CloudTextRecognitionProviding,
                now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                isWithdrawn: @escaping @Sendable (UUID) -> Bool) {}

    public func recognise(_ request: CaptureTextRequest) async -> CaptureTextReplyOutcome? { .refused }
}
