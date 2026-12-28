import Foundation

/// Rechecks Mado's real settings and cancellation before sending a Capture region to Baidu.
public struct CaptureCloudTextPolicy: Sendable {
    private let preferences: any CloudRecognitionPreferencePort
    private let credentials: any CloudCredentialStore
    private let reachability: any NetworkReachabilityPort
    private let cloud: any CloudTextRecognitionProviding
    private let now: @Sendable () -> Date
    private let continuousTime: @Sendable () -> TimeInterval
    private let isWithdrawn: @Sendable (UUID) -> Bool

    public init(preferences: any CloudRecognitionPreferencePort,
                credentials: any CloudCredentialStore,
                reachability: any NetworkReachabilityPort,
                cloud: any CloudTextRecognitionProviding,
                now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                isWithdrawn: @escaping @Sendable (UUID) -> Bool) {
        self.preferences = preferences; self.credentials = credentials; self.reachability = reachability
        self.cloud = cloud; self.now = now; self.continuousTime = continuousTime; self.isWithdrawn = isWithdrawn
    }

    private enum Eligibility {
        case ready(CloudCredentials)
        case refused
        case offline
    }
    private func eligibility() async -> Eligibility {
        guard await preferences.isEnabled(),
              let consent = await preferences.consentRecord(), consent.granted, consent.includesCaptures,
              await preferences.captureConsentAnswer() == .included,
              let keys = await credentials.credentials(), !keys.apiKey.isEmpty, !keys.secretKey.isEmpty else { return .refused }
        guard await reachability.isOnline() else { return .offline }
        return .ready(keys)
    }
    private func current(_ request: CaptureTextRequest) -> Bool {
        !Task.isCancelled && !isWithdrawn(request.nonce)
            && CaptureTextHandoff.isCurrent(createdAt: request.createdAt, deadline: request.deadline,
                                            now: now(), continuousTime: continuousTime())
    }

    public func recognise(_ request: CaptureTextRequest) async -> CaptureTextReplyOutcome? {
        guard current(request) else { return nil }
        switch await eligibility() {
        case .refused: return .refused
        case .offline: return .failure(.offline)
        case .ready: break
        }
        guard current(request) else { return nil }
        // This check avoids starting a provider that was refused before the token wait.
        let second = await eligibility()
        guard current(request) else { return nil }
        switch second {
        case .refused: return .refused
        case .offline: return .failure(.offline)
        case .ready(let keys):
            do {
                let text = try await cloud.recogniseCapture(request.png, credentials: keys, beforeUpload: {
                    guard current(request) else { return false }
                    guard case .ready(let latest) = await eligibility(), latest == keys else { return false }
                    return current(request)
                })
                guard current(request) else { return nil }
                guard let text else {
                    switch await eligibility() {
                    case .refused: return .refused
                    case .offline: return .failure(.offline)
                    case .ready: return nil
                    }
                }
                return .text(text)
            } catch {
                guard current(request) else { return nil }
                return .failure(CloudFallbackReason.from(error: error))
            }
        }
    }
}
