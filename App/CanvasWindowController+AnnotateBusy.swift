import AppKit
import MadoCore
import MadoApplication
import MadoMacUI

/// #1221: one scheduled action of the feedback clock; cancelling it stops it from running.
@MainActor final class AnnotateFeedbackTimer {
    private(set) var isCancelled = false
    /// The real clock's sleeping task; cancelling the timer ends it too (fix1 sweep).
    var task: Task<Void, Never>?
    func cancel() {
        isCancelled = true
        task?.cancel()
    }
}

/// #1221: the time the busy look (0.3 s) and the Result HUD (1.2 s) are counted on; tests advance it by hand.
@MainActor protocol AnnotateFeedbackClock: AnyObject {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer
}

/// #1221: real time on the main actor.
@MainActor final class MainQueueFeedbackClock: AnnotateFeedbackClock {
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> AnnotateFeedbackTimer {
        let timer = AnnotateFeedbackTimer()
        // The task holds the timer until it ends, as before: an unreferenced timer still fires.
        timer.task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !timer.isCancelled else { return }
            action()
        }
        return timer
    }
}

/// #1221: the window's one running action with a busy look (copy; #1222 adds save). It belongs to one Annotate Mode
/// session: leaving drops it with the rest of `annotateViews`, so a result that arrives later finds another operation
/// (or none) and is dropped.
@MainActor final class AnnotateBusyOperation {
    let action: AnnotateBusyAction
    /// Past 0.3 s the button shows the spinner until the end.
    var showsSpinner = false
    var spinnerTimer: AnnotateFeedbackTimer?
    /// fix1 M2: the render; cancelled when the operation ends early, so the decode and its file lease stop too.
    var task: Task<Void, Never>?
    init(action: AnnotateBusyAction) { self.action = action }
}

/// #1221 (P7-11, EDIT-07, EDIT-08): 拷贝's busy state and Result HUD.
extension CanvasWindowController {
    /// After a click the spinner waits this long; a copy that ends sooner never shows it.
    static let annotateBusyDelay: TimeInterval = 0.3

    /// A copy runs: 拷贝, 存储, 完成, ⌘C, ⌘S and Esc are dropped from the click on, not queued. Drawing, editing, undo,
    /// redo, tools and typing go on; closing the window and changing the image are not blocked.
    var annotateBusy: Bool { annotateViews.busy != nil }

    /// 拷贝, ⌘C and Edit › Copy. The marks and crop are taken at the click (a pending crop is applied first, so the copy
    /// is the crop the window shows); the clipboard is written only once the image is ready, and ✓ shows only after
    /// the write succeeded.
    func copyAnnotatedImage() {
        guard !annotateBusy else { return }
        // #693: a pending crop is applied first.
        if session.applyPendingCrop() { syncAnnotateUI() }
        guard let state = session.annotateMode, let source = state.fileURL else { return }
        let marks = state.document.marks, crop = state.document.crop
        let operation = AnnotateBusyOperation(action: .copy)
        annotateViews.busy = operation
        operation.spinnerTimer = annotateFeedbackClock.after(Self.annotateBusyDelay) { [weak self, weak operation] in
            guard let self, let operation, self.annotateViews.busy === operation else { return }
            operation.showsSpinner = true
            self.syncAnnotateUI()
        }
        let render = annotateCopyRender ?? { [weak self] source, marks, crop in
            guard let self else { return .failure(.accessLost) }
            return await self.renderAnnotatedCopy(source, marks: marks, crop: crop)
        }
        operation.task = Task { [weak self] in
            let result = await render(source, marks, crop)
            // A cancelled render shows nothing (fix1 M2).
            guard !Task.isCancelled else { return }
            self?.annotateCopyEnded(operation, result)
        }
    }

    /// The copy's result. Dropped without a trace when it is late: the mode ended (a close, an image change, a save
    /// that left) or was entered again, so the operation is no longer this window's.
    private func annotateCopyEnded(_ operation: AnnotateBusyOperation, _ result: Result<CGImage, AnnotatedCopyError>) {
        guard annotateViews.busy === operation, session.isAnnotating else { return }
        operation.spinnerTimer?.cancel()
        annotateViews.busy = nil
        switch result {
        case .success(let image):
            let copied = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            // OQ-2: the clipboard is cleared only right before this write. OQ-1: a refused write is the existing
            // alert's closest reason, “The file couldn't be written.”
            guard annotateClipboardWrite(annotatePasteboard, copied) else { return annotateCopyFailed(.writeFailed) }
            syncAnnotateUI()
            showAnnotateResultHUD(.copied)
        case .failure(let error):
            annotateCopyFailed(error)
        }
    }

    /// The old HUD goes and the button is restored before the existing alert; never ✓. fix1 F1: under an open leave
    /// prompt the alert waits for the answer (`showHeldAnnotateCopyFailure` after 取消; 存储/不存储 drop it).
    private func annotateCopyFailed(_ error: AnnotatedCopyError) {
        removeAnnotateResultHUD()
        annotateViews.heldCopyFailure = error
        syncAnnotateUI()
    }

    /// A leave prompt (Annotate's or the shared departure alert) is waiting for its answer.
    var annotateLeavePromptOpen: Bool { session.annotateMode?.prompt != nil || departureAlertShown }

    /// fix1 F1: shows a copy failure held back while a prompt was open, once none is (a plain ⌘S save does not hold
    /// it: during a save the behaviour stays as before).
    func showHeldAnnotateCopyFailure() {
        guard let error = annotateViews.heldCopyFailure, session.isAnnotating, !annotateLeavePromptOpen else { return }
        annotateViews.heldCopyFailure = nil
        annotateUI.showSaveFailure(error, window: window)
    }

    /// fix1 F1/M2: ends the running copy at once: operation, spinner and render task, and any alert it held back.
    /// Nothing it returns later has an effect. 存储/不存储 in a leave prompt and leaving the mode call it; the caller
    /// syncs the strip.
    func endAnnotateCopy() {
        annotateViews.heldCopyFailure = nil
        guard let operation = annotateViews.busy else { return }
        operation.spinnerTimer?.cancel()
        operation.task?.cancel()
        annotateViews.busy = nil
    }

    /// Replaces any HUD with a new one for its kind's lifetime, counted from now (the successful result). The first
    /// HUD's timer cannot remove the second.
    func showAnnotateResultHUD(_ kind: AnnotateResultHUD.Kind) {
        guard let content = window?.contentView else { return }
        removeAnnotateResultHUD()
        let hud = AnnotateResultHUD(kind: kind)
        hud.announce = { [weak self] message in self?.annotateAnnounce(message, self?.window) }
        // Above the overlay and the strip (z-index 9); it takes no clicks and no focus.
        content.addSubview(hud)
        annotateViews.resultHUD = hud
        hud.present(animated: true)
        annotateViews.resultHUDTimer = annotateFeedbackClock.after(kind.lifetime) { [weak self, weak hud] in
            guard let self, let hud, self.annotateViews.resultHUD === hud else { return }
            self.annotateViews.resultHUD = nil
            self.annotateViews.resultHUDTimer = nil
            // Still reachable while it fades, so nothing can show beside it (fix1 M1).
            self.annotateViews.fadingResultHUD = hud
            hud.dismiss(animated: true)
        }
    }

    /// Removes the HUD at once (a failure, a replacement, leaving the mode), and one still fading out. The fade's own
    /// end only removes its own view, so it cannot touch a newer HUD.
    func removeAnnotateResultHUD() {
        annotateViews.resultHUDTimer?.cancel()
        annotateViews.resultHUDTimer = nil
        annotateViews.resultHUD?.dismiss(animated: false)
        annotateViews.resultHUD = nil
        annotateViews.fadingResultHUD?.dismiss(animated: false)
        annotateViews.fadingResultHUD = nil
    }

    /// Leaving the mode ends the busy state and the HUD with it; their timers never fire.
    func endAnnotateFeedback() {
        endAnnotateCopy()
        removeAnnotateResultHUD()
    }

    /// #1222 (stub; Stub-For: i1222-WI-2): a system panel the save waits on (OQ-1).
    func annotateAwaitingPanel<T>(_ body: () async -> T) async -> T { await body() }

    /// #1222 (stub; Stub-For: i1222-WI-2): keys around the save HUD's button.
    func consumeAnnotateResultHUDKey(_ event: NSEvent) -> Bool? { nil }

    /// The strip's busy look: the action, once past 0.3 s.
    var annotateStripBusy: AnnotateBusyAction? {
        guard let busy = annotateViews.busy, busy.showsSpinner else { return nil }
        return busy.action
    }
}
