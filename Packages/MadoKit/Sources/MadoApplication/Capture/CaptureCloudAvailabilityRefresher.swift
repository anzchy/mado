import Foundation

/// Publishes the helper's advisory bit from Mado's current settings.
public actor CaptureCloudAvailabilityRefresher {
    public init(isEnabled: @escaping @Sendable () async -> Bool,
                consent: @escaping @Sendable () async -> CloudRecognitionConsentRecord?,
                hasKeys: @escaping @Sendable () async -> Bool,
                publish: @escaping @Sendable (Bool) -> Void) {
        // Stub for the RED test.
    }

    public func refresh() async {}
}
