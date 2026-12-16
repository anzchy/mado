import AppKit
import MadoApplication

/// #1066: the viewer window as a quit participant; its review is the T2 departure with the quit reason.
extension CanvasWindowController: EditQuitParticipant {
    var hasUnsavedEdits: Bool { editState.session?.snapshot.isDirty == true }

    func commitPendingEdits() { commitPendingAnnotateWork() }

    /// 保存副本 saves and moves on; 不保存 moves on but discards nothing until the app ends, so a later 取消 keeps
    /// every edit; 取消 or a failed save stops the quit.
    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void) {
        // One departure at a time: a quit while this window is already asking stops.
        guard !editState.departing, !editState.prompting, annotatePendingLeave == nil else { finished(.cancelled); return }
        commitPendingAnnotateWork()
        let moveOn: @MainActor () -> Void = { [weak self] in
            finished(self?.editState.session?.snapshot.isDirty == false ? .saved : .discarded)
        }
        if editRecipeUnsaved {
            requestEditDeparture(.quitApp, proceed: moveOn, refused: { finished(.cancelled) })
            return
        }
        guard session.annotateMode?.needsPrompt == true else { finished(.discarded); return }
        let deferral = EditQuitDiscardDeferral()
        leaveAnnotateMode(.quitApp, proceed: moveOn, refused: {
            finished(deferral.discarded ? .discarded : .cancelled)
        }, intercept: deferral.intercept(reason: .quitApp))
    }
}

/// 不保存 while quitting keeps the marks: Annotate Mode's leave is answered as 取消 and the quit carries on.
@MainActor final class EditQuitDiscardDeferral {
    private(set) var discarded = false

    func intercept(reason: AnnotateLeaveReason) -> @MainActor (AnnotateLeaveChoice) -> Bool {
        { [self] choice in
            guard reason == .quitApp, choice == .discard else { return false }
            discarded = true
            return true
        }
    }
}
