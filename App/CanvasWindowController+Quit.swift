import AppKit
import MadoApplication

/// #1066: the viewer window as a quit participant; its review is the T2 departure with the quit reason.
extension CanvasWindowController: EditQuitParticipant {
    var hasUnsavedEdits: Bool { false }

    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void) { finished(.cancelled) }
}
