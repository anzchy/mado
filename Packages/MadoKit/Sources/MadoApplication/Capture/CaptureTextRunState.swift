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

    public mutating func elapsed(at now: TimeInterval) {}
    public mutating func asking() {}
    public mutating func answered(at now: TimeInterval) {}
    public mutating func result() {}
    public mutating func cancel() {}
    public mutating func supersede() {}
}
