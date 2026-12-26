import AppKit

/// #1223 (P7-11, EDIT-08): 存储 reads 「存储…」/“Save…” at 44 wide when the next save opens the save panel
/// (annotate.html `.text-button.opens-panel { width: 44px; margin: 0 -2px; }`), centred in the 48 strip; the y, the
/// height, the 12 pt label and every other frame stay. The answer comes from the save's own rule, through the state.
extension AnnotateStripView {
    static let savePanelTitle = String(localized: "Save…")

    /// Changes the title, tooltip, accessible name and frame only when the answer changes, and never while the save
    /// button shows its busy ring (the frame stays; the title is right when the ring ends).
    func applySaveTitle(_ opensPanel: Bool) {
        guard opensPanel != shownSaveOpensPanel, let save = button(.save) as? AnnotateButton, save.busyLabel == nil else {
            return
        }
        shownSaveOpensPanel = opensPanel
        let name = opensPanel ? Self.savePanelTitle : Self.name(.save)
        save.title = name
        save.toolTip = "\(name) ⌘S"
        save.setAccessibilityLabel(name)
        var frame = save.frame
        frame.origin.x = opensPanel ? 2 : 4
        frame.size.width = opensPanel ? 44 : 40
        save.frame = frame
        save.needsDisplay = true
    }
}
