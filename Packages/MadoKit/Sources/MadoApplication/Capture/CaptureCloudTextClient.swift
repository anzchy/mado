import Foundation

public enum CaptureCloudTextAttempt: Equatable, Sendable {
    case cloud(String)
    case onDevice(CloudFallbackReason?)
}

/// The helper's bounded wait. The caller runs On-device Recognition after an onDevice answer.
public struct CaptureCloudTextClient: Sendable {
    public init(store: (any CaptureTextHandoffPort)?, mayUseCloud: @escaping @Sendable () -> Bool,
                wake: @escaping @Sendable () async throws -> Void,
                postRequest: @escaping @Sendable () -> Void,
                postWithdraw: @escaping @Sendable () -> Void,
                now: @escaping @Sendable () -> Date,
                continuousTime: @escaping @Sendable () -> TimeInterval,
                poll: @escaping @Sendable () async -> Void) {}

    public func recognise(_ png: Data, selectedAt: TimeInterval) async -> CaptureCloudTextAttempt {
        .onDevice(nil)
    }
}
