import Foundation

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
