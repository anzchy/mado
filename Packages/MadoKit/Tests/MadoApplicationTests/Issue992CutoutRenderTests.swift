import CoreGraphics
import Foundation
import Testing
import MadoCore
@testable import MadoApplication

private let cutoutSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let cutoutLetters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

private func cutoutImage(_ rows: [String]) -> CGImage {
    let width = rows[0].count
    let bytes = rows.flatMap { row in row.flatMap { letter -> [UInt8] in
        let n = cutoutLetters.firstIndex(of: letter)!
        return [UInt8(10 + n * 4), UInt8(240 - n * 3), UInt8(20 + n * 2), 255]
    } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: cutoutSpace,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cutoutPixels(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: cutoutSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

private func cutoutRows(_ image: CGImage) -> [String] {
    let pixels = cutoutPixels(image)
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let offset = (y * image.width + x) * 4
            return cutoutLetters.first { letter in
                let n = cutoutLetters.firstIndex(of: letter)!
                return Array(pixels[offset..<offset + 4]) ==
                    [UInt8(10 + n * 4), UInt8(240 - n * 3), UInt8(20 + n * 2), 255]
            } ?? "?"
        })
    }
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutRenderJoinsTableFragmentsAndReportsSeams() throws {
    // Two staggered four-column fragments, with footer/gap/header rows in between.
    let rows = ["ABCD", "EFGH", "IJKL", "MNOP", "QRST", "UVWX", "YZab", "cdef"]
    let source = cutoutImage(rows)
    var recipe = EditRecipe()
    let band = try recipe.addCutout(top: 2, bottom: 5, sourceWidth: 4, sourceHeight: 8)
    let result = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(result.image.width == 4 && result.image.height == 5)
    #expect(cutoutRows(result.image) == ["ABCD", "EFGH", "UVWX", "YZab", "cdef"])
    #expect(result.seams == [EditRecipeSeam(row: 2, cutoutIDs: [band.id])])
    #expect(cutoutPixels(try EditRecipeRenderer.render(source, recipe: recipe)) == cutoutPixels(result.image))
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutRenderMergedBandsCropAndEdgeSeams() throws {
    let source = cutoutImage(["ABCD", "EFGH", "IJKL", "MNOP", "QRST", "UVWX", "YZab", "cdef"])
    var recipe = EditRecipe()
    let a = try recipe.addCutout(top: 1, bottom: 3, sourceWidth: 4, sourceHeight: 8)
    let b = try recipe.addCutout(top: 2, bottom: 4, sourceWidth: 4, sourceHeight: 8)
    let c = try recipe.addCutout(top: 4, bottom: 5, sourceWidth: 4, sourceHeight: 8)
    let whole = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(cutoutRows(whole.image) == ["ABCD", "UVWX", "YZab", "cdef"])
    #expect(whole.seams == [EditRecipeSeam(row: 1, cutoutIDs: [a.id, b.id, c.id])])
    recipe.crop = CropRect(fromX: 1, fromY: 0, toX: 4, toY: 3, imageWidth: 4, imageHeight: 4)
    let cropped = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(cutoutRows(cropped.image) == ["BCD", "VWX", "Zab"])
    #expect(cropped.seams == [EditRecipeSeam(row: 1, cutoutIDs: [a.id, b.id, c.id])])
    recipe.crop = CropRect(fromX: 0, fromY: 1, toX: 4, toY: 4, imageWidth: 4, imageHeight: 4)
    #expect(try EditRecipeRenderer.renderResult(source, recipe: recipe).seams.isEmpty)

    var edges = EditRecipe()
    _ = try edges.addCutout(top: 0, bottom: 1, sourceWidth: 4, sourceHeight: 8)
    _ = try edges.addCutout(top: 7, bottom: 8, sourceWidth: 4, sourceHeight: 8)
    let edgeResult = try EditRecipeRenderer.renderResult(source, recipe: edges)
    #expect(edgeResult.seams.isEmpty)
    #expect(cutoutRows(edgeResult.image) == ["EFGH", "IJKL", "MNOP", "QRST", "UVWX", "YZab"])
}

@Test(.timeLimit(.minutes(2)), arguments: 0..<8)
func issue992CutoutRenderEverySourceOrientation(_ index: Int) throws {
    let source = cutoutImage(["ABCD", "EFGH", "IJKL"])
    let expected = [
        ["ABCD", "IJKL"], ["IEA", "KGC", "LHD"], ["LKJI", "DCBA"], ["DHL", "BFJ", "AEI"],
        ["DCBA", "LKJI"], ["LHD", "JFB", "IEA"], ["IJKL", "ABCD"], ["AEI", "CGK", "DHL"]
    ]
    let orientation = Orientation.allCases[index]
    var recipe = EditRecipe(orientation: orientation)
    let size = orientation.orientedSize(width: 4, height: 3)
    _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 3)
    let result = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(result.image.width == size.width && result.image.height == size.height - 1)
    #expect(cutoutRows(result.image) == expected[index])
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutRenderStripsMatchWholeBytes() throws {
    let source = cutoutImage(["ABCD", "EFGH", "IJKL", "MNOP", "QRST", "UVWX", "YZab", "cdef"])
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 8)
    _ = try recipe.addCutout(top: 4, bottom: 5, sourceWidth: 4, sourceHeight: 8)
    let whole = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    let bytes = cutoutPixels(whole.image)
    for stripHeight in [1, 256, whole.image.height] {
        var joined: [UInt8] = []
        for start in stride(from: 0, to: whole.image.height, by: stripHeight) {
            let stop = min(start + stripHeight, whole.image.height)
            let strip = try EditRecipeRenderer.renderResult(source, recipe: recipe, rows: start..<stop)
            #expect(strip.image.height == stop - start)
            joined += cutoutPixels(strip.image)
        }
        #expect(joined == bytes)
    }
}
