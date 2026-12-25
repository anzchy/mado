import AppKit
import MadoCore
import MadoApplication
import MadoMacUI

/// #1221: one scheduled action of the feedback clock; cancelling it stops it from running.
@MainActor final class AnnotateFeedbackTimer {
    private(set) var isCancelled = false
    func cancel() { isCancelled = true }
}

/// #1221: the time the busy look (0.3 s) and the Result HUD (1.2 s) are counted on; tests advance it by hand.
@MainActor protocol AnnotateFeedbackClock: AnyObject {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer
}

/// #1221: real time on the main queue (stub).
@MainActor final class MainQueueFeedbackClock: AnnotateFeedbackClock {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer {
        AnnotateFeedbackTimer()
    }
}

/// #1221: the window's one running copy (stub; Stub-For: i1221-WI-2).
@MainActor final class AnnotateBusyOperation {
    let action: AnnotateBusyAction
    var showsSpinner = false
    init(action: AnnotateBusyAction) { self.action = action }
}
