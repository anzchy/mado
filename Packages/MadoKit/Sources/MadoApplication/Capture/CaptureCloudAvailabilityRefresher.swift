import Foundation

public enum CaptureCloudAvailability: String, Sendable, Equatable {
    case off, ask, allowed

    /// The helper treats an unavailable shared store as off.
    public static func shouldHandoff(_ state: CaptureCloudAvailability?) -> Bool {
        switch state {
        case .ask, .allowed: true
        case .off, nil: false
        }
    }
}

/// Publishes the helper's advisory bit from Mado's current settings.
public actor CaptureCloudAvailabilityRefresher {
    private let isEnabled: @Sendable () async -> Bool
    private let consent: @Sendable () async -> CloudRecognitionConsentRecord?
    private let hasKeys: @Sendable () async -> Bool
    private let publish: @Sendable (Bool) -> Void
    private let captureAnswer: (@Sendable () async -> CaptureConsentAnswer)?
    private let publishState: (@Sendable (CaptureCloudAvailability) -> Void)?
    private var generation = 0

    public init(isEnabled: @escaping @Sendable () async -> Bool,
                consent: @escaping @Sendable () async -> CloudRecognitionConsentRecord?,
                hasKeys: @escaping @Sendable () async -> Bool,
                publish: @escaping @Sendable (Bool) -> Void) {
        self.isEnabled = isEnabled
        self.consent = consent
        self.hasKeys = hasKeys
        self.publish = publish
        self.captureAnswer = nil
        self.publishState = nil
    }

    public init(isEnabled: @escaping @Sendable () async -> Bool,
                consent: @escaping @Sendable () async -> CloudRecognitionConsentRecord?,
                captureAnswer: @escaping @Sendable () async -> CaptureConsentAnswer,
                hasKeys: @escaping @Sendable () async -> Bool,
                publishState: @escaping @Sendable (CaptureCloudAvailability) -> Void) {
        self.isEnabled = isEnabled
        self.consent = consent
        self.hasKeys = hasKeys
        self.publish = { _ in }
        self.captureAnswer = captureAnswer
        self.publishState = publishState
    }

    public func refresh() async {
        generation += 1
        let current = generation
        if let captureAnswer, let publishState {
            var state: CaptureCloudAvailability = .off
            if await isEnabled(), let record = await consent(), record.granted, await hasKeys() {
                state = switch await captureAnswer() {
                case .included: .allowed
                case .notAsked: .ask
                case .declined: .off
                }
            }
            if state != .off {
                // An older refresh must not restore permission after any setting changed while it waited.
                let enabledNow = await isEnabled()
                let consentNow = await consent()
                let keysNow = await hasKeys()
                if !enabledNow || consentNow?.granted != true || !keysNow {
                    state = .off
                } else {
                    state = switch await captureAnswer() {
                    case .included: .allowed
                    case .notAsked: .ask
                    case .declined: .off
                    }
                }
            }
            guard current == generation else { return }
            publishState(state)
            return
        }
        var allowed: Bool
        if await isEnabled(), let record = await consent(), record.granted, record.includesCaptures {
            allowed = await hasKeys()
        } else {
            allowed = false
        }
        if allowed {
            let enabledNow = await isEnabled()
            let consentNow = await consent()
            allowed = enabledNow && consentNow?.granted == true && consentNow?.includesCaptures == true
        }
        guard current == generation else { return }
        publish(allowed)
    }
}
