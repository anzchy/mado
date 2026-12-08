import Foundation
import MadoCore

/// P5-03 (#1048): which way a rotate command turns the image.
public enum RotationDirection: Sendable { case left, right }

struct EditRecipeState {
    let generation: UUID
    var recipe: EditRecipe
}

/// P5-03 (#1048): the viewer's EditRecipe. It belongs to the shown image: opening another image starts from the
/// identity recipe, and it is dropped with the Session (ADR-0007). Each rotation is one undo step.
extension ViewerSession {
    /// The recipe of the shown image; the identity recipe when it has none.
    public var editRecipe: EditRecipe { .identity }

    /// Viewer rotate commands: only while viewing a shown, static image outside Annotate Mode.
    public func canEditRecipe(formatIdentifier: String?) -> Bool { false }

    /// Turns the shown image 90°; one undo step on `undoManager`.
    public func rotate(_ direction: RotationDirection, undoManager: UndoManager?) {}

    /// Forgets the recipe and its undo steps (the image changed or the window closes).
    public func dropEditRecipe(undoManager: UndoManager?) {}
}
