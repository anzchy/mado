import Foundation

/// A Capture Bar region selected for Baidu. The deadline uses a boot-wide continuous clock.
public struct CaptureTextRequest: Equatable, Sendable {
    public let nonce: UUID
    public let createdAt: Date
    public let deadline: TimeInterval
    public let png: Data
    public let frontApp: CaptureTableRequest.FrontApp?

    public init(nonce: UUID = UUID(), createdAt: Date, deadline: TimeInterval,
                png: Data, frontApp: CaptureTableRequest.FrontApp? = nil) {
        self.nonce = nonce
        self.createdAt = createdAt
        self.deadline = deadline
        self.png = png
        self.frontApp = frontApp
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
    public let outcome: CaptureTextReplyOutcome

    public init(nonce: UUID, createdAt: Date, deadline: TimeInterval,
                outcome: CaptureTextReplyOutcome) {
        self.nonce = nonce
        self.createdAt = createdAt
        self.deadline = deadline
        self.outcome = outcome
    }
}

public enum CaptureTextHandoff {
    public static let freshness: TimeInterval = 60
    public static let timeout: TimeInterval = 10

    /// A deadline from another boot cannot be more than one run ahead of this boot's continuous clock.
    public static func isCurrent(createdAt: Date, deadline: TimeInterval,
                                 now: Date,
                                 continuousTime: TimeInterval) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age >= 0 && age <= freshness && deadline.isFinite && continuousTime.isFinite
            && continuousTime >= 0 && deadline > continuousTime && deadline - continuousTime <= timeout
    }
}

/// The helper's local clock for notice liveness. Suspended time does not advance it.
public enum CaptureSuspendingClock {
    private static let clock = SuspendingClock()
    private static let start = clock.now
    public static func seconds() -> TimeInterval {
        let elapsed = start.duration(to: clock.now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1_000_000_000_000_000_000
    }
}

/// No image or recognised text is stored with a paused notice.
public enum CaptureTextNoticeState: Equatable, Sendable {
    case asking(remaining: TimeInterval)
    case resumed(createdAt: Date, deadline: TimeInterval)
}

public protocol CaptureTextNoticeLease: Sendable {
    func end()
}

public protocol CaptureTextNoticePort: Sendable {
    func beginAsking(nonce: UUID, remaining: TimeInterval) -> (any CaptureTextNoticeLease)?
    func noticeState(nonce: UUID) -> CaptureTextNoticeState?
    func resume(nonce: UUID, createdAt: Date, deadline: TimeInterval) -> Bool
    func noticeOwnerAlive() -> Bool
    func noticeBeat(nonce: UUID) -> UInt64?
    @discardableResult func advanceNoticeBeat(nonce: UUID) -> Bool
    func clearNotice(nonce: UUID)
}

public extension CaptureTextNoticePort {
    func noticeBeat(nonce: UUID) -> UInt64? { nil }
    @discardableResult func advanceNoticeBeat(nonce: UUID) -> Bool { false }
}

/// A one-shot signal that an app launch serves a Capture in the background, independent of request locks.
public protocol CaptureBackgroundLaunchMarkPort: Sendable {
    func write(now: Date) -> Bool
    func take(now: Date) -> Bool
    func clear()
    /// Empties the mark only while it is still the one written at `writtenAt` (#1273 fix1 F2).
    func clear(writtenAt: Date)
}

public enum CaptureBackgroundLaunch {
    public static func shouldDeferViewer(tableHandoff: Bool, mark: (any CaptureBackgroundLaunchMarkPort)?,
                                         now: Date) -> Bool {
        let textHandoff = mark?.take(now: now) == true
        return tableHandoff || textHandoff
    }
}

/// Decision for a viewer suppressed by the text launch mark.
public struct CaptureMarkedLaunchActivation {
    private let heldByMark: Bool
    private let launchedAt: TimeInterval
    private var revealed = false

    public init(heldByMark: Bool, launchedAt: TimeInterval) {
        self.heldByMark = heldByMark
        self.launchedAt = launchedAt
    }

    public mutating func shouldShow(at: TimeInterval, ownActivation: Bool) -> Bool {
        guard heldByMark, !revealed, !ownActivation, at.isFinite, launchedAt.isFinite,
              at >= launchedAt, at - launchedAt <= 3 else { return false }
        revealed = true
        return true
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
