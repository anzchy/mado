import CoreGraphics
import MadoCore

/// P5-03 (#1048): the one transform from a source image and an EditRecipe to the output image. The screen preview
/// calls it; the P5-04 export will call it too. CoreGraphics only; no file I/O.
public enum EditRecipeRenderer {
    /// `image` is upright (as decoded for the screen); the result is `recipe` applied to it.
    /// The identity recipe returns `image` itself. Otherwise the pixels are remapped exactly (no interpolation) by the
    /// EXIF-orientation drawing the Annotated Copy already uses, with no marks; its bitmap keeps the source's colour
    /// space and depth. Throws `AnnotationFlattener.Failure.contextUnavailable` when no bitmap can be made.
    public static func render(_ image: CGImage, recipe: EditRecipe) throws -> CGImage {
        guard !recipe.isIdentity else { return image }
        let crop = recipe.crop.map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        return try AnnotationFlattener.flatten(image, orientation: recipe.orientation.exifValue, marks: [], crop: crop)
    }
}
