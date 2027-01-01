import AppKit
import MadoMacUI

extension CanvasWindowController {
    /// As rotate and flip, and only while the canvas can open a box now: the current frame is on screen, with no recipe
    /// render out. A rotation queues on the recipe; a box needs the pixels it is drawn on (#1050 slice 2).
    var canCropFromMenu: Bool { canRotateFromMenu && canvas.canBeginInternalCrop }

    func beginCrop() {
        guard canCropFromMenu else { return }
        observeEditRecipe()
        selectTextAdapter.cancel()
        guard (try? canvas.beginInternalCrop(reserveBottom: true)) == true else { return }
        syncCropBar()
    }

    func syncCropBar() {
        guard let cropBar, let chromeOverlay else { return }
        let open = session.hasCropDraft
        let wasOpen = !cropBar.isHidden
        chromeOverlay.setCropDraft(open)
        cropBar.isHidden = !open
        cropBar.setAccessibilityHidden(!open)
        cropBar.pixelSize = open ? canvas.internalCropPixelSize : nil
        cropBar.needsLayout = true
        if open {
            canvas.nextKeyView = cropBar.cancelKeyView
            cropBar.cancelKeyView.nextKeyView = cropBar.acceptKeyView
            cropBar.acceptKeyView.nextKeyView = canvas
        } else if wasOpen {
            // #1050 audit r1 M5: only a bar that was open gives the loop back, chrome and state-host buttons both;
            // focus returns to the canvas only while the viewer is what is shown.
            chromeOverlay.linkKeyViews(to: canvas)
            relinkRecogniseTextNotice()
            if let window, session.mode == .viewing, !gridShellVisible, !canvas.isHidden {
                session.updateFocus(.canvas)
                window.makeFirstResponder(canvas)
            }
        }
    }

    /// Bare Esc, ← and → while a draft is open go to the box (the canvas's own key handling) before the main menu.
    func performCropDraftKey(_ event: NSEvent) -> Bool {
        guard session.hasCropDraft, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              [53, 123, 124].contains(event.keyCode) else { return false }
        canvas.keyDown(with: event)
        return true
    }

    func cropTab(reverse: Bool) {
        guard session.hasCropDraft, let window else { return }
        let target: NSView
        if window.firstResponder === canvas { target = reverse ? cropBar.acceptKeyView : cropBar.cancelKeyView }
        else if window.firstResponder === cropBar.cancelKeyView { target = reverse ? canvas : cropBar.acceptKeyView }
        else { target = reverse ? cropBar.cancelKeyView : canvas }
        // The window refuses the canvas while the Session's focus is elsewhere (a bar button counts as a panel).
        if target === canvas { session.updateFocus(.canvas) }
        window.makeFirstResponder(target)
    }

    func cancelCrop() {
        guard session.hasCropDraft else { return }
        try? canvas.cancelInternalCrop()
        syncCropBar()
    }

    func acceptCrop() {
        guard session.hasCropDraft else { return }
        _ = try? canvas.confirmInternalCrop(undoManager: window?.undoManager)
        syncCropBar()
    }
}
