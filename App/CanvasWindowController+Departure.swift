import AppKit
import MadoApplication
import MadoCore
import OSLog

/// Departure decisions and quit refusals: reasons, counts and outcomes only, never file names (#1065 fix1).
let editDepartureLogger = Logger(subsystem: "io.github.anzchy.mado", category: "edit")

/// #1065 (P5-07, EDIT-06): what the one departure alert names: the shown file and why the window is leaving it.
struct EditDeparturePrompt: Equatable {
    let fileName: String
    let reason: AnnotateLeaveReason
}

/// The one native alert for leaving unsaved edits (owner wording, 2026-12-10): 保存副本 (Return), 不保存 (⌘D),
/// 取消 (Esc, ⌘.). The layout is the system's.
enum EditDepartureAlert {
    static func make(_ prompt: EditDeparturePrompt, localize: (String) -> String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(format: localize("Save changes to ‘%@’?"), prompt.fileName)
        let body = localize("Save an edited copy or discard your changes. The original file stays unchanged.")
        alert.informativeText = prompt.reason == .quitApp ? joined(body, localize(notRestored)) : body
        let save = alert.addButton(withTitle: localize("Save Copy"))
        let discard = alert.addButton(withTitle: localize("Don't Save"))
        let cancel = alert.addButton(withTitle: localize("Cancel"))
        save.keyEquivalent = "\r"
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        // NSAlert gives Esc only to a button titled "Cancel" in English; 取消 needs it too (⌘. follows Esc).
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        return alert
    }

    /// Quit, logout and restart only (#1066, owner-confirmed wording, 2026-12-13): nothing unsaved comes back on relaunch (ADR-0007).
    static let notRestored = "Unsaved edits are not restored when you reopen Mado."

    /// Chinese sentences run on after 。; others take a space.
    private static func joined(_ body: String, _ sentence: String) -> String {
        body.hasSuffix("。") ? body + sentence : body + " " + sentence
    }

    static func choice(for response: NSApplication.ModalResponse) -> AnnotateLeaveChoice {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertSecondButtonReturn: .discard
        default: .cancel
        }
    }

    /// Marks and a rotation together: no single save writes both yet (owner-confirmed wording, 2026-12-13, #1066).
    static func mixedRefusal(localize: (String) -> String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = localize("These edits can't be saved together yet")
        alert.informativeText = localize("Save the marks with ⌘S in Annotate Mode first, or choose Don't Save.")
        alert.addButton(withTitle: localize("OK"))
        return alert
    }

    /// The app's catalog.
    static func localized(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }
}

extension CanvasWindowController {
    /// Asks through the shared alert on this window.
    func presentEditDepartureAlert(_ prompt: EditDeparturePrompt,
                                   answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        // One departure at a time: a second request while asking is refused, as 取消.
        guard !editState.prompting else { answer(.cancel); return }
        editState.prompting = true
        let alert = EditDepartureAlert.make(prompt, localize: EditDepartureAlert.localized)
        editState.runAlert(alert, window) { [weak self] response in
            self?.editState.prompting = false
            answer(EditDepartureAlert.choice(for: response))
            self?.syncAnnotateUI()
        }
    }

    /// Every request that replaces the shown image asks here first; false holds it, and `retry` runs it again once
    /// the edits were saved or discarded.
    func editAllowsImageChange(retry: @escaping @MainActor () -> Void) -> Bool {
        if editState.bypassGate { return true }
        guard !editState.departing else {
            session.dropAnnotateOnShow()
            return false
        }
        // Unsaved marks alone (or nothing): Annotate Mode's own leave asks through the same alert.
        guard editRecipeUnsaved else { return annotateAllowsImageChange(retry: retry) }
        session.dropAnnotateOnShow()
        requestEditDeparture(.changeImage, proceed: retry)
        return false
    }

    /// The Session's gate for ←/→ and 返回网格: silent (and leaves an annotate-on-show intent alone) unless the viewer's
    /// edits are unsaved or a departure is pending.
    func editDepartureGate(retry: @escaping @MainActor () -> Void) -> Bool {
        guard !editState.bypassGate, editState.departing || editRecipeUnsaved else { return true }
        return editAllowsImageChange(retry: retry)
    }

    /// The close button and ⌘W while the viewer's edits are unsaved; nil leaves the decision to Annotate Mode.
    func editShouldClose() -> Bool? {
        if editState.bypassGate { return true }
        guard !editState.departing else { return false }
        guard editRecipeUnsaved else { return nil }
        let answer = AnnotateSyncAnswer()
        requestEditDeparture(.closeWindow, proceed: { [weak self] in
            if answer.waiting { answer.value = true } else { self?.window?.close() }
        }, refused: {
            if answer.waiting { answer.value = false }
        })
        answer.waiting = false
        return answer.value == true
    }

    /// A Save Copy or a departure is running: rotate, flip, Undo and Annotate entry wait, so no edit lands while its
    /// copy is written (#1065 fix1).
    var editsHeldForSave: Bool { departureAlertShown || editedCopyTask != nil || editedCopyInFlight != nil }

    /// The viewer's recipe (or a crop draft) differs from the last saved copy.
    var editRecipeUnsaved: Bool {
        !(editState.session?.unsavedParts ?? []).isDisjoint(with: [.recipe, .cropDraft])
    }

    @discardableResult private func sendEdit(_ event: EditSessionEvent) -> EditSessionDecision? {
        reconcileEditSession()
        return try? editState.current?.send(event)
    }

    /// Typed text becomes a mark and a drawn crop is applied before anything decides what is unsaved, so one alert
    /// covers them (#1065 fix1); leaving Annotate Mode did this already, but only after the alert was chosen.
    func commitPendingAnnotateWork() {
        guard session.isAnnotating, annotatePendingLeave == nil, session.annotateMode?.isSaving != true else { return }
        commitAnnotateText()
        session.applyPendingCrop()
        syncAnnotateUI()
    }

    /// One departure: asks once for everything unsaved, then saves or discards, then runs `proceed`.
    func requestEditDeparture(_ reason: AnnotateLeaveReason, proceed: @escaping @MainActor () -> Void,
                              refused: @escaping @MainActor () -> Void = {}) {
        commitPendingAnnotateWork()
        endFailedLanding()
        let destination: EditSessionDeparture = switch reason {
        case .closeWindow: .close
        case .quitApp: .quit
        case .escape, .changeImage: .replace(UUID())
        }
        guard let decision = sendEdit(.requestDeparture(destination)) else { proceed(); return }
        switch decision {
        case .ask: break
        case .proceed(let attempt):
            completeEditDeparture(attempt, reason: reason, destination: destination, discard: false, proceed: proceed,
                                  refused: refused)
            return
        default:
            refused()
            return
        }
        editState.departing = true
        syncAnnotateUI() // #1236: the canvas waits for the answer and the save
        // A window released while asking still answers: the departure did not happen (#1065 fix1).
        let finish: @MainActor (EditSessionDecision?, Bool) -> Void = { [weak self] decision, discard in
            guard let self else { return refused() }
            self.editState.departing = false
            let left: Bool = if case .proceed? = decision { true } else { false }
            editDepartureLogger.info(
                "departure \(String(describing: reason), privacy: .public): \(left ? "left" : "stayed", privacy: .public)")
            if case .proceed(let attempt)? = decision {
                self.completeEditDeparture(attempt, reason: reason, destination: destination, discard: discard,
                                           proceed: proceed, refused: refused)
            } else {
                self.sendEdit(.cancelDeparture)
                refused()
            }
            self.syncAnnotateUI()
        }
        if session.annotateMode?.needsPrompt == true {
            // Marks and a rotation: Annotate Mode's leave asks once; 保存副本 cannot write both and keeps them.
            // 不保存 while quitting keeps both until the app ends (#1066).
            let deferral = EditQuitDiscardDeferral(), deferQuitDiscard = deferral.intercept(reason: reason)
            leaveAnnotateMode(reason, proceed: { [weak self] in
                finish(self?.sendEdit(.discardAndProceed), reason != .quitApp)
            }, refused: { [weak self] in
                finish(deferral.discarded ? self?.sendEdit(.discardAndProceed) : nil, false)
            }, intercept: { [weak self] choice in
                if deferQuitDiscard(choice) { return true }
                guard choice == .save, let self else { return false }
                self.editState.runAlert(EditDepartureAlert.mixedRefusal(localize: EditDepartureAlert.localized),
                                        self.window) { _ in }
                return true
            })
            return
        }
        let prompt = EditDeparturePrompt(fileName: session.imageLoader.fileURL?.lastPathComponent ?? "", reason: reason)
        annotateUI.askToLeave(prompt, window: window) { [weak self] choice in
            guard let self else { return refused() }
            if choice != .cancel { self.endAnnotateCopy() } // #1221 fix1 F1
            switch choice {
            case .cancel: finish(nil, false)
            case .discard: finish(self.sendEdit(.discardAndProceed), reason != .quitApp)
            case .save: self.runDepartureSave { decision in finish(decision, false) }
            }
        }
    }

    /// 保存副本: the viewer's ⌘S Save Copy, reported with the departure's token; the departure continues only when
    /// that save succeeded for the approved edit revision. A Save Copy already running (this image's ⌘S, or one an
    /// earlier image started) is waited for first: when it saved every edit the departure goes on without a second
    /// copy (#1065 fix1).
    private func runDepartureSave(finished: @escaping @MainActor (EditSessionDecision?) -> Void) {
        // After the alert's sheet has gone: Save Copy is not offered while a sheet is attached.
        Task { @MainActor [weak self] in
            guard let self else { return finished(nil) }
            await self.waitForRunningSaveCopy()
            if self.editState.current?.snapshot.isDirty == false { return finished(self.sendEdit(.discardAndProceed)) }
            guard case .save(let token)? = self.sendEdit(.saveAndProceed) else { return finished(nil) }
            self.editState.departureSave = (token, finished)
            // #1236: Annotate Mode stays while the copy is written; only a successful save leaves it
            // (`completeEditDeparture`), so a failure or a cancelled panel keeps the tool, zoom, focus and undo.
            self.requestSaveEditedCopy(forDeparture: true)
            // Save Copy refused to start: the departure ends here, keeping the edits.
            if self.editState.departureSave?.token == token {
                self.editState.departureSave = nil
                finished(self.sendEdit(.saveFinished(token, success: false)))
            }
        }
    }

    /// Until no Save Copy runs and its result reached the session (each task is awaited once, so a finished one that
    /// is still referenced cannot spin).
    private func waitForRunningSaveCopy() async {
        var awaited: Set<Task<SaveEditedCopyResult, Never>> = []
        while let running = editedCopyTask, awaited.insert(running).inserted { _ = await running.value }
        while let settling = editState.saveSettling {
            editState.saveSettling = nil
            await settling.value
        }
        reconcileEditSession()
    }

    /// The departure was approved: the command runs, and the edits end with the old session. Leaving the image ends
    /// that session only once the replacement shows (the recipe belongs to the old load), so an open that fails keeps
    /// every edit, or the saved revision, as it was (#1065 fix1); closing and quitting end it now. An edit that reached
    /// the session after the answer keeps the window on the image and asks again (#1065 fix1).
    private func completeEditDeparture(_ attempt: EditSessionDepartureAttempt, reason: AnnotateLeaveReason,
                                       destination: EditSessionDeparture, discard: Bool,
                                       proceed: @escaping @MainActor () -> Void,
                                       refused: @escaping @MainActor () -> Void) {
        let approved: Bool
        if case .replace(let target) = destination {
            // Asked on a copy: the real session stays until the replacement shows.
            reconcileEditSession()
            var probe = editState.current
            let replacement = probe.map { EditSessionImage(id: target, pixelRevision: target,
                                                           location: $0.snapshot.image.location) }
            approved = (try? probe?.send(.departureCompleted(attempt: attempt, replacement: replacement))) != .ask
            if approved { editState.landing = (attempt, session.imageLoader.generation) }
        } else {
            approved = sendEdit(.departureCompleted(attempt: attempt, replacement: nil)) != .ask
            if approved, discard { session.dropEditRecipe(undoManager: window?.undoManager) }
        }
        guard approved else {
            sendEdit(.cancelDeparture)
            requestEditDeparture(reason, proceed: proceed, refused: refused)
            return
        }
        if session.isAnnotating, session.annotateMode?.needsPrompt != true { leaveAnnotateMode(.escape, proceed: {}) }
        editState.bypassGate = true
        proceed()
        editState.bypassGate = false
        reconcileEditSession()
    }

    /// A departure that never showed its replacement (its open failed and the image stayed) ends here, so the edits
    /// are asked about again (#1065 fix1).
    private func endFailedLanding() {
        reconcileEditSession()
        guard let landing = editState.landing else { return }
        editState.landing = nil
        sendEdit(.departureFailed(attempt: landing.attempt))
    }
}
