import AppKit
import MadoMacUI

extension CanvasWindowController {
    var canCropFromMenu: Bool { canRotateFromMenu }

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
        if wasOpen && !open, let window {
            session.updateFocus(.canvas)
            window.makeFirstResponder(canvas)
        }
        if open {
            canvas.nextKeyView = cropBar.cancelKeyView
            cropBar.cancelKeyView.nextKeyView = cropBar.acceptKeyView
            cropBar.acceptKeyView.nextKeyView = canvas
        } else {
            chromeOverlay.linkKeyViews(to: canvas)
        }
    }

    func cropTab(reverse: Bool) {
        guard session.hasCropDraft, let window else { return }
        let target: NSView
        if window.firstResponder === canvas { target = reverse ? cropBar.acceptKeyView : cropBar.cancelKeyView }
        else if window.firstResponder === cropBar.cancelKeyView { target = reverse ? canvas : cropBar.acceptKeyView }
        else { target = reverse ? cropBar.cancelKeyView : canvas }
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
