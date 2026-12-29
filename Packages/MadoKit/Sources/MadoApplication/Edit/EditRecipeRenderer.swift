import CoreGraphics
import Foundation
import MadoCore

public struct EditRecipeSeam: Hashable, Sendable {
    public let row: Int
    public let cutoutIDs: [UUID]
    public init(row: Int, cutoutIDs: [UUID]) { self.row = row; self.cutoutIDs = cutoutIDs }
}

public struct EditRecipeRenderResult: Sendable {
    public let image: CGImage
    public let seams: [EditRecipeSeam]
    public init(image: CGImage, seams: [EditRecipeSeam]) { self.image = image; self.seams = seams }
}

/// P5-03 (#1048, #1050): the one transform from a source image and an EditRecipe to the output image.
/// Screen preview and P5-04 export use it. CoreGraphics only; no file I/O.
public enum EditRecipeRenderer {
    /// Render the requested output rows independently; nil renders the whole output.
    public static func renderResult(_ image: CGImage, recipe: EditRecipe,
                                    rows: Range<Int>? = nil) throws -> EditRecipeRenderResult {
        // Stub-For: i992-WI-2
        return EditRecipeRenderResult(image: try render(image, recipe: recipe), seams: [])
    }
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
