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
    static func make(_ prompt: EditDeparturePrompt, localize: (String) -> String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(format: localize("Save changes to ‘%@’?"), prompt.fileName)
        alert.informativeText = localize("Save an edited copy or discard your changes. The original file stays unchanged.")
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

    static func choice(for response: NSApplication.ModalResponse) -> AnnotateLeaveChoice {
        switch response {
        case .alertFirstButtonReturn: .save
        case .alertSecondButtonReturn: .discard
        default: .cancel
        }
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
        annotateAllowsImageChange(retry: retry)
    }
}
