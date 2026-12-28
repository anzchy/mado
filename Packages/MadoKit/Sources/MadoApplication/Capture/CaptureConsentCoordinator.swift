import Foundation

public enum CaptureConsentChoice: Sendable, Equatable { case agree, decline, dismiss }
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
        guard !Task.isCancelled, !isWithdrawn(request.nonce),
              CaptureTextHandoff.isCurrent(createdAt: request.createdAt, deadline: request.deadline,
                                           now: now(), continuousTime: continuousTime()),
              await preferences.isEnabled(), await preferences.consentRecord()?.granted == true,
              await credentials.credentials() != nil else { return .refused }
        switch await preferences.captureConsentAnswer() {
        case .included: return .ready(request)
        case .declined: return .refused
        case .notAsked: break
        }
        var remaining = request.deadline - continuousTime()
        var acquired: (any CaptureTextNoticeLease)?
        while remaining > 0 && remaining <= CaptureTextHandoff.timeout &&
                !Task.isCancelled && !isWithdrawn(request.nonce) {
            acquired = notice.beginAsking(nonce: request.nonce, remaining: remaining)
            if acquired != nil { break }
            try? await Task.sleep(for: .milliseconds(25))
            remaining = request.deadline - continuousTime()
        }
        guard let lease = acquired else { return .refused }
        var clear = true
        defer {
            if clear { notice.clearNotice(nonce: request.nonce) }
            lease.end()
        }
        let choice = await present(request.nonce)
        guard !Task.isCancelled, !isWithdrawn(request.nonce), choice != .dismiss,
              await preferences.isEnabled(), await preferences.consentRecord()?.granted == true,
              await credentials.credentials() != nil else { return .refused }
        let latest = await preferences.captureConsentAnswer()
        let answer: CaptureConsentAnswer
        let owner = UUID()
        if latest == .notAsked {
            answer = choice == .agree ? .included : .declined
            await preferences.setCaptureConsentAnswer(answer, ownedBy: owner)
            await didChange()
        } else {
            answer = latest // Settings changed while the notice was visible.
        }
        if Task.isCancelled || isWithdrawn(request.nonce) {
            if latest == .notAsked {
                if await preferences.restoreCaptureConsentAnswer(ifOwnedBy: owner) { await didChange() }
            }
            return .refused
        }
        guard choice == .agree, answer == .included else { return .refused }
        let resumedAt = now()
        let deadline = continuousTime() + remaining
        guard deadline.isFinite, CaptureTextHandoff.isCurrent(createdAt: resumedAt, deadline: deadline,
                                                               now: now(), continuousTime: continuousTime()),
              notice.resume(nonce: request.nonce, createdAt: resumedAt, deadline: deadline) else {
            if latest == .notAsked {
                if await preferences.restoreCaptureConsentAnswer(ifOwnedBy: owner) { await didChange() }
            }
            return .refused
        }
        if Task.isCancelled || isWithdrawn(request.nonce) {
            if latest == .notAsked {
                if await preferences.restoreCaptureConsentAnswer(ifOwnedBy: owner) { await didChange() }
            }
            return .refused
        }
        clear = false // The helper must observe resumed before it takes the final reply.
        return .ready(CaptureTextRequest(nonce: request.nonce, createdAt: resumedAt,
                                         deadline: deadline, png: request.png, frontApp: request.frontApp))
    }
}
