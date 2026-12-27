import Foundation
import Darwin

/// A Capture Bar region selected for Baidu. The deadline uses a boot-wide continuous clock.
public struct CaptureTextRequest: Equatable, Sendable {
    public let nonce: UUID
    public let createdAt: Date
    public let deadline: TimeInterval
    public let bootEpoch: Int64
    public let png: Data

    public init(nonce: UUID = UUID(), createdAt: Date, deadline: TimeInterval,
                bootEpoch: Int64 = CaptureTextHandoff.bootEpoch, png: Data) {
        self.nonce = nonce
        self.createdAt = createdAt
        self.deadline = deadline
        self.bootEpoch = bootEpoch
        self.png = png
    }
}

public enum CaptureTextReplyOutcome: Equatable, Sendable {
    case text(String)
    case failure(CloudFallbackReason)
    /// Settings changed after the helper's advisory shared-state check.
    case refused
}

public struct CaptureTextReply: Equatable, Sendable {
    public let nonce: UUID
    public let createdAt: Date
    public let deadline: TimeInterval
    public let bootEpoch: Int64
    public let outcome: CaptureTextReplyOutcome

    public init(nonce: UUID, createdAt: Date, deadline: TimeInterval,
                bootEpoch: Int64 = CaptureTextHandoff.bootEpoch, outcome: CaptureTextReplyOutcome) {
        self.nonce = nonce
        self.createdAt = createdAt
        self.deadline = deadline
        self.bootEpoch = bootEpoch
        self.outcome = outcome
    }
}

public enum CaptureTextHandoff {
    public static let launchArgument = "--mado-capture-text"
    public static let freshness: TimeInterval = 60
    public static let timeout: TimeInterval = 10
    /// kern.boottime is stable across Mado and its helper and changes when the Mac reboots.
    public static let bootEpoch: Int64 = {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return 0 }
        return Int64(boot.tv_sec)
    }()
    public static func isHandoffLaunch(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains(launchArgument)
    }

    /// The deadline must belong to this boot and be no farther than one run in the future.
    public static func isCurrent(createdAt: Date, deadline: TimeInterval,
                                 bootEpoch: Int64 = CaptureTextHandoff.bootEpoch, now: Date,
                                 continuousTime: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return bootEpoch > 0 && bootEpoch == self.bootEpoch && age >= 0 && age <= freshness && deadline.isFinite && continuousTime.isFinite
            && continuousTime >= 0 && deadline > continuousTime && deadline - continuousTime <= timeout
    }
}

public protocol CaptureTextHandoffPort: Sendable {
    @discardableResult func writeRequest(_ request: CaptureTextRequest) -> Bool
    func takeRequest(now: Date, continuousTime: TimeInterval) -> CaptureTextRequest?
    func withdraw(_ nonce: UUID, now: Date)
    func isWithdrawn(_ nonce: UUID) -> Bool
    @discardableResult func writeReply(_ reply: CaptureTextReply, now: Date, continuousTime: TimeInterval) -> Bool
    func takeReply(nonce: UUID, now: Date, continuousTime: TimeInterval) -> CaptureTextReply?
    func sweep(now: Date)
    func clearOnHelperLaunch()
}
