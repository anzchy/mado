import Foundation
import MadoCore

/// P5-03 (#1048): which way a rotate command turns the image.
public enum RotationDirection: Sendable { case left, right }

/// The displayed axis mirrored by a viewer flip command.
public enum FlipAxis: Sendable { case horizontal, vertical }

struct EditRecipeState {
    let generation: UUID
    var recipe: EditRecipe
    var pendingCrop: PendingCrop?
}

struct PendingCrop {
    let sourceWidth: Int
    let sourceHeight: Int
    var rect: CropRect?
}

/// P5-03 (#1048, #1049): the viewer's EditRecipe. It belongs to the shown image: opening another image starts from
/// the identity recipe, and it is dropped with the Session (ADR-0007). Each rotation or flip is one undo step.
extension ViewerSession {
    public var pendingCrop: CropRect? { nil }

    @discardableResult public func beginCrop(sourceWidth: Int, sourceHeight: Int) -> Bool {
        false
    }

    @discardableResult public func setPendingCrop(fromX: Int, fromY: Int, toX: Int, toY: Int) -> Bool {
        false
    }

    @discardableResult public func confirmCrop(undoManager: UndoManager?, actionName: String? = nil) -> Bool {
        false
    }

    public func cancelCrop() {}
    /// The recipe of the shown image; the identity recipe when it has none.
    public var editRecipe: EditRecipe {
        guard let editRecipeState, editRecipeState.generation == imageLoader.generation else { return .identity }
        return editRecipeState.recipe
    }

    /// Viewer rotate commands: only while viewing a shown, static image outside Annotate Mode (never while typing).
    public func canEditRecipe(formatIdentifier: String?) -> Bool {
        guard !isAnnotating, imageLoader.presented != nil, EditRecipe.isEditable(formatIdentifier: formatIdentifier)
        else { return false }
        return AnnotateModeState.canEnter(mode: mode, hasImage: host?.hasImage == true, status: imageStatus,
                                          focus: inspectorFocus.focus)
    }

    /// Turns the shown image 90°; one undo step on `undoManager`, named `actionName` (Edit › Undo <name>). Nothing
    /// happens without a shown image or in Annotate Mode, which keeps its own crop and undo (EDIT-07).
    public func rotate(_ direction: RotationDirection, undoManager: UndoManager?, actionName: String? = nil) {
        guard !isAnnotating, imageLoader.presented != nil else { return }
        let orientation = editRecipe.orientation
        var recipe = editRecipe
        recipe.orientation = direction == .right ? orientation.rotatedRight() : orientation.rotatedLeft()
        setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
    }

    /// Flips the displayed image along `axis`; one undo step on the same window UndoManager used by rotation.
    public func flip(_ axis: FlipAxis, undoManager: UndoManager?, actionName: String? = nil) {
        guard !isAnnotating, imageLoader.presented != nil else { return }
        var recipe = editRecipe
        recipe.orientation = axis == .horizontal
            ? recipe.orientation.flippedHorizontally()
            : recipe.orientation.flippedVertically()
        setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
    }

    /// Forgets the recipe and its undo steps (the image changed or the window closes).
    public func dropEditRecipe(undoManager: UndoManager?) {
        undoManager?.removeAllActions(withTarget: self)
        let changed = !editRecipe.isIdentity
        editRecipeState = nil
        if changed { onEditRecipeChange?() }
    }

    /// Records `recipe` for the shown image; Undo puts back the recipe before it, and Redo this one again.
    private func setEditRecipe(_ recipe: EditRecipe, undoManager: UndoManager?, actionName: String?) {
        let previous = editRecipe, generation = imageLoader.generation
        if let undoManager {
            // One step per change, whether or not a run-loop event groups it; Undo and Redo group their own. A window's
            // undo manager groups by event: opening a group there also opens the event's group, so two changes in one
            // event turn would be one step, and naming the action after the group closed opens an empty event group
            // that the next Undo would take (#1048 fix1). So event grouping is off while this group is made, and the
            // name is set inside it.
            let grouping = !undoManager.isUndoing && !undoManager.isRedoing
            let byEvent = undoManager.groupsByEvent
            if grouping {
                undoManager.groupsByEvent = false
                undoManager.beginUndoGrouping()
            }
            undoManager.registerUndo(withTarget: self) { [weak undoManager] session in
                guard session.imageLoader.generation == generation else { return }
                session.setEditRecipe(previous, undoManager: undoManager, actionName: actionName)
            }
            if let actionName { undoManager.setActionName(actionName) }
            if grouping {
                undoManager.endUndoGrouping()
                undoManager.groupsByEvent = byEvent
            }
        }
        editRecipeState = EditRecipeState(generation: generation, recipe: recipe, pendingCrop: nil)
        onEditRecipeChange?()
    }
}
