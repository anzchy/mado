import CoreGraphics
import MadoCore

/// P5-03 (#1048): the one transform from a source image and an EditRecipe to the output image. The screen preview
/// calls it; the P5-04 export will call it too. CoreGraphics only; no file I/O.
public enum EditRecipeRenderer {
    public enum Failure: Error, Equatable { case contextUnavailable }

    /// `image` is upright (as decoded for the screen); the result is `recipe` applied to it.
    public static func render(_ image: CGImage, recipe: EditRecipe) throws -> CGImage {
        throw Failure.contextUnavailable
    }
}
