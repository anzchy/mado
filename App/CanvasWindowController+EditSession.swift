import AppKit
import Observation
import MadoApplication
import MadoCore

/// #1065 (P5-07, EDIT-06): the window's one Edit Session over the shown image, and the departure in progress.
@MainActor final class EditSessionWindowState {
    /// The shown image's session, brought up to date with the window first; nil while no image is shown.
    var session: EditSession? {
        get { reconcile?(); return current }
        set { current = newValue }
    }
    /// The session as last reconciled.
    var current: EditSession?
    /// Takes in the window's image, recipe and marks (set by the window controller).
    var reconcile: (@MainActor () -> Void)?
    /// The image load the session belongs to; another load starts a new session.
    var generation: UUID?
    /// The departure alert is up, or the Save Copy it started is running: one departure at a time.
    var prompting = false
    /// Set while an approved departure re-runs its command, so the gate lets that one through.
    var bypassGate = false
    /// A departure is asking or saving: other departures and browsing keys wait.
    var departing = false
    /// An approved departure from this load whose replacement has not shown yet (#1065 fix1).
    var landing: (attempt: EditSessionDepartureAttempt, generation: UUID)?
    /// A finished Save Copy's result still being reported to the session (#1065 fix1: a departure waits for it).
    var saveSettling: Task<Void, Never>?
    /// The Save Copy a departure's 保存副本 started, with the model's token, and what follows it.
    var departureSave: (token: EditSessionSaveToken, finished: @MainActor (EditSessionDecision?) -> Void)?
    /// Runs the departure alert as a sheet on the window (tests answer it instead).
    var runAlert: @MainActor (NSAlert, NSWindow?, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = {
        alert, window, answer in
        if let window, window.isVisible {
            alert.beginSheetModal(for: window) { response in MainActor.assumeIsolated { answer(response) } }
        } else {
            answer(alert.runModal())
        }
    }
}

extension CanvasWindowController {
    /// The session after taking in the window's current image, recipe and unsaved marks.
    var editSessionSnapshot: EditSessionSnapshot? { editState.session?.snapshot }

    /// Brings the session up to date with the window; a new image starts a new, clean session.
    func reconcileEditSession() {
        // The replacement shows: the approved departure's old session ends with it (#1065 fix1).
        if let landing = editState.landing,
           session.imageLoader.fileURL == nil || session.imageLoader.generation != landing.generation {
            editState.landing = nil
        }
        guard let location = session.imageLoader.fileURL else {
            editState.current = nil
            editState.generation = nil
            window?.isDocumentEdited = false
            return
        }
        let generation = session.imageLoader.generation
        if editState.current == nil || editState.generation != generation {
            // A load is one pixel revision of one image: the session never carries edits into another load.
            editState.current = EditSession(image: EditSessionImage(id: generation, pixelRevision: generation,
                                                                    location: location))
            editState.generation = generation
        }
        // Marks count only while Annotate Mode holds unsaved ones; once saved (or with none) they are not a change.
        let marks = session.annotateMode.flatMap { $0.needsPrompt ? $0.document : nil } ?? AnnotationDocument()
        _ = try? editState.current?.send(.recipe(session.editRecipe))
        _ = try? editState.current?.send(.annotations(marks))
        window?.isDocumentEdited = editState.current?.snapshot.isDirty ?? false
    }

    /// Keeps the session and the edited dot in step with the image, the recipe and the marks.
    func observeEditSessionInputs() {
        if editState.reconcile == nil {
            editState.reconcile = { [weak self] in self?.reconcileEditSession() }
            // ←/→ from the chrome and 返回网格 reach the Session without passing through `route`.
            session.departureGate = { [weak self] retry in self?.editDepartureGate(retry: retry) ?? true }
        }
        withObservationTracking {
            _ = session.imageLoader.generation
            _ = session.imageLoader.fileURL
            _ = session.editRecipe
            _ = session.annotateMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reconcileEditSession()
                self.observeEditSessionInputs()
            }
        }
        reconcileEditSession()
    }

    /// ⌘S Save Copy started (or ended): a success moves the session's saved checkpoint.
    func editedCopyTaskChanged(_ task: Task<SaveEditedCopyResult, Never>?, previous: Task<SaveEditedCopyResult, Never>?) {
        guard let task, task != previous else { return }
        reconcileEditSession()
        let departure = editState.departureSave
        editState.departureSave = nil
        let token: EditSessionSaveToken
        if let departure { token = departure.token } else {
            guard case .save(let started)? = try? editState.current?.send(.beginSaveCopy) else { return }
            token = started
        }
        let settling = Task { @MainActor [weak self] in
            let result = await task.value
            guard let self else { departure?.finished(nil); return }
            var saved = false
            if case .saved = result { saved = true }
            let decision = try? self.editState.current?.send(.saveFinished(token, success: saved))
            self.reconcileEditSession()
            departure?.finished(decision)
        }
        editState.saveSettling = settling
    }
}
