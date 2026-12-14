import Foundation

/// The summary alert's answer (#1066): 审查更改… (Return), 全部放弃 (⌘D), 取消 (Esc, ⌘.).
public enum EditQuitSummaryChoice: Equatable, Sendable {
    case reviewChanges, discardAll, cancel
}

/// How one window's own departure alert ended during a quit review.
public enum EditQuitWindowOutcome: Equatable, Sendable {
    case saved, discarded, cancelled, saveFailed
}

/// What the app does next while quitting with unsaved edits (#1066, P5-07).
public enum EditQuitAction<ID: Hashable & Sendable>: Equatable, Sendable {
    /// Nothing (more) is unsaved, or 全部放弃: quit now; saved copies stay saved.
    case terminate
    /// 取消, or a save failed: the quit stops and every edit not yet saved stays.
    case cancelQuit
    /// Two or more windows are dirty: ask once for all of them.
    case showSummary(count: Int)
    /// This window's own departure alert (quit wording).
    case review(ID)
    /// An answer that does not belong to the step in progress; nothing changes.
    case ignored
}

/// The quit sequence over the dirty windows, in order; pure, so its decisions are tested without AppKit.
public struct EditQuitReview<ID: Hashable & Sendable>: Sendable {
    public init(dirty: [ID]) {}

    /// The first step of the quit.
    public mutating func start() -> EditQuitAction<ID> { .ignored }

    public mutating func answerSummary(_ choice: EditQuitSummaryChoice) -> EditQuitAction<ID> { .ignored }

    public mutating func answerWindow(_ id: ID, _ outcome: EditQuitWindowOutcome) -> EditQuitAction<ID> { .ignored }
}
