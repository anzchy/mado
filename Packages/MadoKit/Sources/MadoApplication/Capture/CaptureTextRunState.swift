import Foundation

/// The observable lifecycle of one Capture text selection. Time is supplied by the caller.
public struct CaptureTextRunState: Sendable {
    public enum Phase: Equatable, Sendable {
        case selected, working, asking, result, cancelled, superseded
    }

    public private(set) var phase: Phase = .selected
    public let clipboardChangeCount: Int
    public private(set) var workingSince: TimeInterval

    public init(selectedAt: TimeInterval, clipboardChangeCount: Int) {
        self.clipboardChangeCount = clipboardChangeCount
        self.workingSince = selectedAt
    }

    public var showsWorking: Bool { phase == .working }
    public var acceptsResult: Bool { phase == .selected || phase == .working }
    public func mayCopy(currentChangeCount: Int) -> Bool {
        acceptsResult && currentChangeCount == clipboardChangeCount
    }

    public mutating func elapsed(at now: TimeInterval) {
        guard phase == .selected, now.isFinite, now - workingSince >= 0.5 else { return }
        phase = .working
    }
    public mutating func asking() {
        guard acceptsResult else { return }
        phase = .asking
    }
    public mutating func answered(at now: TimeInterval) {
        guard phase == .asking else { return }
        workingSince = now
        phase = .selected
    }
    public mutating func result() {
        guard acceptsResult else { return }
        phase = .result
    }
    public mutating func cancel() {
        guard phase != .superseded, phase != .result else { return }
        phase = .cancelled
    }
    public mutating func supersede() {
        guard phase != .result else { return }
        phase = .superseded
    }
}
