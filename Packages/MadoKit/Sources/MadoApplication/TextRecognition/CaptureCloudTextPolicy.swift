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
              let keys = await credentials.credentials(), !keys.apiKey.isEmpty, !keys.secretKey.isEmpty else { return .refused }
        guard await reachability.isOnline() else { return .offline }
        return .ready(keys)
    }
    private func current(_ request: CaptureTextRequest) -> Bool {
        !Task.isCancelled && !isWithdrawn(request.nonce)
            && CaptureTextHandoff.isCurrent(createdAt: request.createdAt, deadline: request.deadline,
                                            bootEpoch: request.bootEpoch,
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
        // Recheck just before the provider takes the image, since Settings can change during a token wait.
        let second = await eligibility()
        guard current(request) else { return nil }
        switch second {
        case .refused: return .refused
        case .offline: return .failure(.offline)
        case .ready(let keys):
            do {
                let text = try await cloud.recognise(request.png, credentials: keys)
                guard current(request) else { return nil }
                return .text(text)
            } catch {
                guard current(request) else { return nil }
                return .failure(CloudFallbackReason.from(error: error))
            }
        }
    }
}
