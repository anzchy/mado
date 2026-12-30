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
    var sourceWidth: Int?
    var sourceHeight: Int?

    init(generation: UUID, recipe: EditRecipe, pendingCrop: PendingCrop? = nil) {
        self.init(generation: generation, recipe: recipe, pendingCrop: pendingCrop,
                  sourceWidth: nil, sourceHeight: nil)
    }

    init(generation: UUID, recipe: EditRecipe, pendingCrop: PendingCrop?,
         sourceWidth: Int?, sourceHeight: Int?) {
        self.generation = generation
        self.recipe = recipe
        self.pendingCrop = pendingCrop
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
    }
}

struct PendingCrop {
    let sourceWidth: Int
    let sourceHeight: Int
    var rect: CropRect?
    var recipe: EditRecipe?
}

/// P5-03 (#1048, #1049): the viewer's EditRecipe. It belongs to the shown image: opening another image starts from
/// the identity recipe, and it is dropped with the Session (ADR-0007). Each rotation or flip is one undo step.
extension ViewerSession {
    @discardableResult public func addCutout(top: Int, bottom: Int, sourceWidth: Int, sourceHeight: Int,
                                               undoManager: UndoManager?, actionName: String?,
                                               id: UUID = UUID()) throws -> Cutout {
        guard !isAnnotating, imageLoader.presented != nil, sourceWidth > 0, sourceHeight > 0 else {
            throw CutoutFailure.unavailable
        }
        if let draft = pendingCrop {
            var draftRecipe = editRecipe
            draftRecipe.crop = draft
            _ = try draftRecipe.addCutout(top: top, bottom: bottom, sourceWidth: sourceWidth,
                                           sourceHeight: sourceHeight, id: id)
        }
        var recipe = editRecipe
        let band = try recipe.addCutout(top: top, bottom: bottom, sourceWidth: sourceWidth,
                                        sourceHeight: sourceHeight, id: id)
        if editRecipeState?.generation == imageLoader.generation {
            editRecipeState?.sourceWidth = sourceWidth
            editRecipeState?.sourceHeight = sourceHeight
        } else {
            editRecipeState = EditRecipeState(generation: imageLoader.generation, recipe: .identity,
                                              pendingCrop: nil, sourceWidth: sourceWidth,
                                              sourceHeight: sourceHeight)
        }
        setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
        return band
    }

    public func removeCutout(id: UUID, undoManager: UndoManager?, actionName: String?) throws {
        guard !isAnnotating, imageLoader.presented != nil,
              editRecipeState?.generation == imageLoader.generation,
              let width = editRecipeState?.sourceWidth, let height = editRecipeState?.sourceHeight else {
            throw CutoutFailure.unavailable
        }
        var recipe = editRecipe
        try recipe.removeCutout(id: id, sourceWidth: width, sourceHeight: height)
        setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
    }

    public var pendingCrop: CropRect? {
        guard editRecipeState?.generation == imageLoader.generation else { return nil }
        return editRecipeState?.pendingCrop?.rect
    }

    public var hasCropDraft: Bool {
        editRecipeState?.generation == imageLoader.generation && editRecipeState?.pendingCrop != nil
    }

    @discardableResult public func beginCrop(sourceWidth: Int, sourceHeight: Int) -> Bool {
        guard !isAnnotating, imageLoader.presented != nil, sourceWidth > 0, sourceHeight > 0 else { return false }
        let draft = PendingCrop(sourceWidth: sourceWidth, sourceHeight: sourceHeight, rect: nil, recipe: nil)
        if editRecipeState?.generation == imageLoader.generation {
            editRecipeState?.pendingCrop = draft
            editRecipeState?.sourceWidth = sourceWidth
            editRecipeState?.sourceHeight = sourceHeight
        } else {
            editRecipeState = EditRecipeState(generation: imageLoader.generation, recipe: .identity,
                                              pendingCrop: draft, sourceWidth: sourceWidth,
                                              sourceHeight: sourceHeight)
        }
        recognitionInputEpoch &+= 1
        return true
    }

    @discardableResult public func setPendingCrop(fromX: Int, fromY: Int, toX: Int, toY: Int) -> Bool {
        guard !isAnnotating, imageLoader.presented != nil,
              editRecipeState?.generation == imageLoader.generation,
              let draft = editRecipeState?.pendingCrop else { return false }
        let size = editRecipe.joinedSize(sourceWidth: draft.sourceWidth, sourceHeight: draft.sourceHeight)
        let rect = CropRect(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                            imageWidth: size.width, imageHeight: size.height)
        var draftRecipe = editRecipe
        draftRecipe.crop = rect
        editRecipeState?.pendingCrop?.rect = rect
        editRecipeState?.pendingCrop?.recipe = draftRecipe
        return true
    }

    @discardableResult public func confirmCrop(undoManager: UndoManager?, actionName: String? = nil) -> Bool {
        guard !isAnnotating, imageLoader.presented != nil,
              editRecipeState?.generation == imageLoader.generation,
              let draft = editRecipeState?.pendingCrop, draft.rect != nil,
              let draftRecipe = draft.recipe else { return false }
        var recipe = draftRecipe
        do {
            for band in recipe.cutouts {
                try recipe.removeCutout(id: band.id, sourceWidth: draft.sourceWidth,
                                         sourceHeight: draft.sourceHeight)
            }
            for band in editRecipe.cutouts {
                _ = try recipe.addCutout(top: band.top, bottom: band.bottom,
                                          sourceWidth: draft.sourceWidth,
                                          sourceHeight: draft.sourceHeight, id: band.id)
            }
        } catch { return false }
        editRecipeState?.pendingCrop = nil
        guard recipe != editRecipe else { return false }
        setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
        return true
    }

    public func cancelCrop() {
        guard editRecipeState?.generation == imageLoader.generation else { return }
        editRecipeState?.pendingCrop = nil
    }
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
    @discardableResult public func rotate(_ direction: RotationDirection, undoManager: UndoManager?,
                                           actionName: String? = nil) -> CutoutFailure? {
        guard !isAnnotating, imageLoader.presented != nil else { return nil }
        let orientation = editRecipe.orientation
        let next = direction == .right ? orientation.rotatedRight() : orientation.rotatedLeft()
        do {
            let recipe = try recipeChangingOrientation(to: next)
            setEditRecipe(recipe, undoManager: undoManager, actionName: actionName)
            return nil
        } catch let failure as CutoutFailure { return failure }
        catch { return .unavailable }
    }

    /// Flips the displayed image along `axis`; one undo step on the same window UndoManager used by rotation.
    @discardableResult public func flip(_ axis: FlipAxis, undoManager: UndoManager?,
                                         actionName: String? = nil) -> CutoutFailure? {
        guard !isAnnotating, imageLoader.presented != nil else { return nil }
        let recipe = editRecipe
        let next = axis == .horizontal
            ? recipe.orientation.flippedHorizontally()
            : recipe.orientation.flippedVertically()
        do {
            let updated = try recipeChangingOrientation(to: next)
            setEditRecipe(updated, undoManager: undoManager, actionName: actionName)
            return nil
        } catch let failure as CutoutFailure { return failure }
        catch { return .unavailable }
    }

    private func recipeChangingOrientation(to orientation: Orientation) throws -> EditRecipe {
        let recipe = editRecipe
        guard editRecipeState?.generation == imageLoader.generation,
              let width = editRecipeState?.sourceWidth, let height = editRecipeState?.sourceHeight else {
            guard recipe.cutouts.isEmpty else { throw CutoutFailure.unavailable }
            return EditRecipe(orientation: orientation, crop: recipe.crop)
        }
        return try recipe.reorienting(to: orientation, sourceWidth: width, sourceHeight: height)
    }

    /// Forgets the recipe and its undo steps (the image changed or the window closes).
    public func dropEditRecipe(undoManager: UndoManager?) {
        undoManager?.removeAllActions(withTarget: self)
        let changed = !editRecipe.isIdentity
        editRecipeState = nil
        if changed { onEditRecipeChange?() }
    }

    /// Records `recipe` for the shown image; Undo puts back the recipe before it, and Redo this one again.
    private func setEditRecipe(_ recipe: EditRecipe, undoManager: UndoManager?, actionName: String?,
                               restoreDraft: PendingCrop? = nil, expectedDraft: PendingCrop? = nil) {
        let previous = editRecipe, generation = imageLoader.generation
        let beforeDraft = editRecipeState?.generation == generation ? editRecipeState?.pendingCrop : nil
        var draft = beforeDraft
        let width = editRecipeState?.generation == generation ? editRecipeState?.sourceWidth : nil
        let height = editRecipeState?.generation == generation ? editRecipeState?.sourceHeight : nil
        if let beforeDraft, let expectedDraft,
           beforeDraft.sourceWidth == expectedDraft.sourceWidth,
           beforeDraft.sourceHeight == expectedDraft.sourceHeight,
           beforeDraft.rect == expectedDraft.rect,
           beforeDraft.recipe == expectedDraft.recipe {
            draft = restoreDraft
        } else if let draftRecipeBefore = draft?.recipe, let width, let height {
            var draftRecipe = draftRecipeBefore
            do {
                if previous.orientation != recipe.orientation {
                    draftRecipe = try draftRecipe.reorienting(to: recipe.orientation,
                                                                sourceWidth: width, sourceHeight: height)
                } else if previous.cutouts != recipe.cutouts {
                    let before = Set(previous.cutouts.map(\.id))
                    let after = Set(recipe.cutouts.map(\.id))
                    if let added = recipe.cutouts.first(where: { !before.contains($0.id) }) {
                        _ = try draftRecipe.addCutout(top: added.top, bottom: added.bottom,
                                                       sourceWidth: width, sourceHeight: height, id: added.id)
                    } else if let removed = previous.cutouts.first(where: { !after.contains($0.id) }) {
                        try draftRecipe.removeCutout(id: removed.id, sourceWidth: width, sourceHeight: height)
                    }
                }
                draft?.rect = draftRecipe.crop
                draft?.recipe = draftRecipe
            } catch {
                // Keep the draft open, but an incompatible recipe leaves nothing to confirm.
                draft?.rect = nil
                draft?.recipe = nil
            }
        }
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
                session.setEditRecipe(previous, undoManager: undoManager, actionName: actionName,
                                      restoreDraft: beforeDraft, expectedDraft: draft)
            }
            if let actionName { undoManager.setActionName(actionName) }
            if grouping {
                undoManager.endUndoGrouping()
                undoManager.groupsByEvent = byEvent
            }
        }
        editRecipeState = EditRecipeState(generation: generation, recipe: recipe, pendingCrop: draft,
                                          sourceWidth: width, sourceHeight: height)
        onEditRecipeChange?()
    }
}
