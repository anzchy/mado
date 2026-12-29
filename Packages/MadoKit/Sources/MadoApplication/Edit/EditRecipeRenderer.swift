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
        if recipe.cutouts.isEmpty {
            let whole = try render(image, recipe: recipe)
            guard let rows else { return EditRecipeRenderResult(image: whole, seams: []) }
            guard rows.lowerBound >= 0, rows.upperBound <= whole.height, !rows.isEmpty,
                  let slice = whole.cropping(to: CGRect(x: 0, y: rows.lowerBound,
                                                        width: whole.width, height: rows.count)) else {
                throw AnnotationFlattener.Failure.contextUnavailable
            }
            return EditRecipeRenderResult(image: slice, seams: [])
        }

        let size = recipe.orientation.orientedSize(width: image.width, height: image.height)
        let runs = recipe.cutoutRuns()
        let joinedHeight = recipe.joinedSize(sourceWidth: image.width, sourceHeight: image.height).height
        guard joinedHeight > 0 else { throw AnnotationFlattener.Failure.contextUnavailable }
        let crop = recipe.crop ?? CropRect(fromX: 0, fromY: 0, toX: size.width, toY: joinedHeight,
                                           imageWidth: size.width, imageHeight: joinedHeight)
        let requested = rows ?? 0..<crop.height
        guard requested.lowerBound >= 0, requested.upperBound <= crop.height, !requested.isEmpty,
              let context = AnnotationFlattener.bitmap((crop.width, requested.count),
                                                       format: AnnotationFlattener.BitmapFormat(image)) else {
            throw AnnotationFlattener.Failure.contextUnavailable
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        let visible = (crop.y + requested.lowerBound)..<(crop.y + requested.upperBound)
        var sourceStart = 0
        var joinedStart = 0
        var seams: [EditRecipeSeam] = []

        func drawPart(until sourceEnd: Int) {
            let partLength = sourceEnd - sourceStart
            if partLength > 0 {
                let partRows = joinedStart..<(joinedStart + partLength)
                let lower = max(partRows.lowerBound, visible.lowerBound)
                let upper = min(partRows.upperBound, visible.upperBound)
                if lower < upper {
                    context.saveGState()
                    context.clip(to: CGRect(x: 0, y: requested.count - (upper - visible.lowerBound),
                                            width: crop.width, height: upper - lower))
                    context.translateBy(x: -CGFloat(crop.x),
                                        y: CGFloat(requested.count - size.height + sourceStart - joinedStart + visible.lowerBound))
                    context.concatenate(AnnotationFlattener.uprightTransform(
                        width: CGFloat(image.width), height: CGFloat(image.height),
                        orientation: recipe.orientation.exifValue))
                    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                    context.restoreGState()
                }
                joinedStart += partLength
            }
            sourceStart = sourceEnd
        }

        for run in runs {
            drawPart(until: run.top)
            if run.top > 0 && run.bottom < size.height, joinedStart > visible.lowerBound,
               joinedStart < visible.upperBound {
                seams.append(EditRecipeSeam(row: joinedStart - visible.lowerBound, cutoutIDs: run.ids))
            }
            sourceStart = run.bottom
        }
        drawPart(until: size.height)
        guard let result = context.makeImage() else { throw AnnotationFlattener.Failure.contextUnavailable }
        return EditRecipeRenderResult(image: result, seams: seams)
    }
    /// `image` is upright (as decoded for the screen); the result is `recipe` applied to it.
    /// The identity recipe returns `image` itself. Otherwise the pixels are remapped exactly (no interpolation) by the
    /// EXIF-orientation drawing the Annotated Copy already uses, with no marks; its bitmap keeps the source's colour
    /// space and depth. Throws `AnnotationFlattener.Failure.contextUnavailable` when no bitmap can be made.
    public static func render(_ image: CGImage, recipe: EditRecipe) throws -> CGImage {
        guard !recipe.isIdentity else { return image }
        if !recipe.cutouts.isEmpty { return try renderResult(image, recipe: recipe).image }
        let crop = recipe.crop.map {
            CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
        }
        return try AnnotationFlattener.flatten(image, orientation: recipe.orientation.exifValue, marks: [], crop: crop)
    }
}
