import Foundation

public enum CaptureCloudAvailability: String, Sendable, Equatable {
    case off, ask, allowed
}

/// Publishes the helper's advisory bit from Mado's current settings.
public actor CaptureCloudAvailabilityRefresher {
    private let isEnabled: @Sendable () async -> Bool
    private let consent: @Sendable () async -> CloudRecognitionConsentRecord?
    private let hasKeys: @Sendable () async -> Bool
    private let publish: @Sendable (Bool) -> Void
    private var generation = 0

    public init(isEnabled: @escaping @Sendable () async -> Bool,
                consent: @escaping @Sendable () async -> CloudRecognitionConsentRecord?,
                hasKeys: @escaping @Sendable () async -> Bool,
                publish: @escaping @Sendable (Bool) -> Void) {
        self.isEnabled = isEnabled
        self.consent = consent
        self.hasKeys = hasKeys
        self.publish = publish
    }

    public init(isEnabled: @escaping @Sendable () async -> Bool,
                consent: @escaping @Sendable () async -> CloudRecognitionConsentRecord?,
                captureAnswer: @escaping @Sendable () async -> CaptureConsentAnswer,
                hasKeys: @escaping @Sendable () async -> Bool,
                publishState: @escaping @Sendable (CaptureCloudAvailability) -> Void) {
        self.init(isEnabled: isEnabled, consent: consent, hasKeys: hasKeys, publish: { _ in
            publishState(.off)
        })
    }

    public func refresh() async {
        generation += 1
        let current = generation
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
