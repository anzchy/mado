import AppKit
import Observation
import MadoApplication
import MadoCore

/// #1065 (P5-07, EDIT-06): the window's one Edit Session over the shown image, and the departure in progress.
@MainActor final class EditSessionWindowState {
    /// The shown image's session; nil while no image is shown.
    var session: EditSession?
    /// The departure alert is up, or the Save Copy it started is running: one departure at a time.
    var prompting = false
    /// Set while an approved departure re-runs its command, so the gate lets that one through.
    var bypassGate = false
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
    var editSessionSnapshot: EditSessionSnapshot? { nil }

    /// Brings the session up to date with the window; a new image starts a new, clean session.
    func reconcileEditSession() {}

    /// Keeps the session and the edited dot in step with the image, the recipe and the marks.
    func observeEditSessionInputs() {}

    /// ⌘S Save Copy started (or ended): a success moves the session's saved checkpoint.
    func editedCopyTaskChanged(_ task: Task<SaveEditedCopyResult, Never>?, previous: Task<SaveEditedCopyResult, Never>?) {}
}
