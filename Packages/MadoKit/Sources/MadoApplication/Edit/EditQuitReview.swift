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
    private enum Phase: Sendable { case idle, summary, reviewing(Int), finished }
    private let dirty: [ID]
    private var phase = Phase.idle

    public init(dirty: [ID]) { self.dirty = dirty }

    /// The first step of the quit.
    public mutating func start() -> EditQuitAction<ID> {
        guard case .idle = phase else { return .ignored }
        switch dirty.count {
        case 0: return finish(.terminate)
        case 1: return review(0)
        default:
            phase = .summary
            return .showSummary(count: dirty.count)
        }
    }

    public mutating func answerSummary(_ choice: EditQuitSummaryChoice) -> EditQuitAction<ID> {
        guard case .summary = phase else { return .ignored }
        switch choice {
        case .reviewChanges: return review(0)
        // Nothing is discarded before quitting: the edits simply end with the app.
        case .discardAll: return finish(.terminate)
        case .cancel: return finish(.cancelQuit)
        }
    }

    public mutating func answerWindow(_ id: ID, _ outcome: EditQuitWindowOutcome) -> EditQuitAction<ID> {
        guard case .reviewing(let index) = phase, dirty[index] == id else { return .ignored }
        switch outcome {
        case .saved, .discarded: return index + 1 < dirty.count ? review(index + 1) : finish(.terminate)
        case .cancelled, .saveFailed: return finish(.cancelQuit)
        }
    }

    private mutating func review(_ index: Int) -> EditQuitAction<ID> {
        phase = .reviewing(index)
        return .review(dirty[index])
    }

    private mutating func finish(_ action: EditQuitAction<ID>) -> EditQuitAction<ID> {
        phase = .finished
        return action
    }
}
