import AppKit
import Observation
import MadoApplication
import MadoCore
import MadoMacUI

/// #1048 (P5-03, EDIT-01): View › Rotate Left/Right (⌘R / ⌥⌘R) on the shown image's EditRecipe. No edit mode: the
/// canvas shows the image through the recipe, each rotation is one step on the window's undo manager (Edit › Undo,
/// ⌘Z / ⇧⌘Z), and the source file is never written. Untested native wiring; the recipe, its undo steps and the
/// transform are package-tested.
extension CanvasWindowController {
    /// Enabled only while viewing a shown, still image outside Annotate Mode, with no sheet open and no Save Copy or
    /// departure running (#1065 fix1).
    var canRotateFromMenu: Bool {
        guard !session.hasCropDraft, !gridShellVisible, !canvas.isHidden, canvas.hasImage, window?.attachedSheet == nil,
              !editsHeldForSave else { return false }
        return session.canEditRecipe(formatIdentifier: canvas.formatIdentifier)
    }

    var canFlipFromMenu: Bool { canRotateFromMenu }

    /// A shown GIF, PDF or RAW image: the menu says why rotating is off instead of doing nothing.
    var showsRotateUnavailableReason: Bool {
        !gridShellVisible && !canvas.isHidden && canvas.hasImage && !session.isAnnotating
            && !EditRecipe.isEditable(formatIdentifier: canvas.formatIdentifier)
    }

    var showsFlipUnavailableReason: Bool { showsRotateUnavailableReason }

    func rotate(_ direction: RotationDirection, actionName: String) {
        guard canRotateFromMenu else { return }
        observeEditRecipe()
        // The name is set inside the rotation's own undo group (#1048 fix1); naming it afterwards on the window's
        // event-grouped undo manager opened an empty group that the next Undo took.
        session.rotate(direction, undoManager: window?.undoManager, actionName: actionName)
    }

    func flip(_ axis: FlipAxis, actionName: String) {
        guard canFlipFromMenu else { return }
        observeEditRecipe()
        session.flip(axis, undoManager: window?.undoManager, actionName: actionName)
    }

    /// Wired on the first rotation; before it the recipe is the identity and nothing needs redrawing.
    private func observeEditRecipe() {
        guard session.onEditRecipeChange == nil else { return }
        session.onEditRecipeChange = { [weak self] in self?.editRecipeChanged() }
        observeEditRecipeImage()
        observeEditRecipeAnnotate()
    }

    private func editRecipeChanged() {
        // Text found on the image before the change sits in the wrong place now; it is found again on the new frame.
        selectTextAdapter.cancel()
        canvas.refreshEditRecipe()
    }

    /// Another image starts from the identity recipe; its undo steps go with it, so Undo never turns the next image.
    private func observeEditRecipeImage() {
        withObservationTracking {
            _ = session.imageLoader.generation
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.session.dropEditRecipe(undoManager: self.window?.undoManager)
                self.observeEditRecipeImage()
            }
        }
    }

    /// Annotate Mode works on the image as decoded (EDIT-07 is separate); the recipe shows again when it ends.
    private func observeEditRecipeAnnotate() {
        withObservationTracking {
            _ = session.isAnnotating
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.session.editRecipe.isIdentity {
                    self.selectTextAdapter.cancel()
                    self.canvas.refreshEditRecipe()
                }
                self.observeEditRecipeAnnotate()
            }
        }
    }
}
