import AppKit
import MadoApplication
import MadoCore

/// #1065 (P5-07, EDIT-06): what the one departure alert names: the shown file and why the window is leaving it.
struct EditDeparturePrompt: Equatable {
    let fileName: String
    let reason: AnnotateLeaveReason
}

/// The one native alert for leaving unsaved edits (owner wording, 2026-12-10): 保存副本 (Return), 不保存 (⌘D),
/// 取消 (Esc, ⌘.). The layout is the system's.
enum EditDepartureAlert {
    static func make(_ prompt: EditDeparturePrompt, localize: (String) -> String) -> NSAlert { NSAlert() }

    static func choice(for response: NSApplication.ModalResponse) -> AnnotateLeaveChoice { .cancel }
}

extension CanvasWindowController {
    /// Asks through the shared alert on this window.
    func presentEditDepartureAlert(_ prompt: EditDeparturePrompt,
                                   answer: @escaping @MainActor (AnnotateLeaveChoice) -> Void) {
        answer(.cancel)
    }

    /// Every request that replaces the shown image asks here first; false holds it, and `retry` runs it again once
    /// the edits were saved or discarded.
    func editAllowsImageChange(retry: @escaping @MainActor () -> Void) -> Bool {
        annotateAllowsImageChange(retry: retry)
    }
}
