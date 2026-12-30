import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
@testable import MadoApplication
import MadoInfrastructure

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

@Test(.timeLimit(.minutes(2)))
func issue992CutoutExportPreservesSourceFileAndOmitsRemovedRows() throws {
    let source = cutoutImage(["ABCD", "EFGH", "IJKL", "MNOP"])
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mado-992-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("source.png")
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, source, nil)
    #expect(CGImageDestinationFinalize(destination))
    let original = try Data(contentsOf: url)
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 1, bottom: 3, sourceWidth: 4, sourceHeight: 4)
    let encoded = try ExportEncoder().encode(source: url, recipe: recipe, options: ExportOptions(format: .png))
    #expect(try Data(contentsOf: url) == original)
    let reopened = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
    let result = try #require(CGImageSourceCreateImageAtIndex(reopened, 0, nil))
    #expect(cutoutRows(result) == ["ABCD", "MNOP"])
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutRenderPreservesP3DepthAndAlpha() throws {
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    for bits in [8, 16] {
        let bytesPerComponent = bits / 8
        let bytesPerRow = 2 * 4 * bytesPerComponent
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
        let context = try #require(CGContext(data: nil, width: 2, height: 4, bitsPerComponent: bits,
                                             bytesPerRow: bytesPerRow, space: p3, bitmapInfo: info.rawValue))
        context.setFillColor(CGColor(colorSpace: p3, components: [0.2, 0.4, 0.6, 0.5])!)
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        let image = try #require(context.makeImage())
        var recipe = EditRecipe()
        _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: 2, sourceHeight: 4)
        let result = try EditRecipeRenderer.renderResult(image, recipe: recipe)
        #expect(result.image.width == 2 && result.image.height == 3)
        #expect(result.image.bitsPerComponent == bits)
        #expect(result.image.colorSpace?.name == p3.name)
        #expect(result.image.alphaInfo == .premultipliedLast)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue992CutoutOddTwoXEdgesAndReal256RowStrips() throws {
    let source = cutoutImage((0..<520).map { String(cutoutLetters[$0 % cutoutLetters.count]) })
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 3, bottom: 7, sourceWidth: 1, sourceHeight: 520)
    _ = try recipe.addCutout(top: 275, bottom: 279, sourceWidth: 1, sourceHeight: 520)
    let whole = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(whole.image.height == 512)
    let expectedRows = (0..<520).filter { !(3..<7).contains($0) && !(275..<279).contains($0) }
        .map { String(cutoutLetters[$0 % cutoutLetters.count]) }
    #expect(cutoutRows(whole.image) == expectedRows)
    let bytes = cutoutPixels(whole.image)
    for height in [1, 256, 512] {
        var assembled: [UInt8] = []
        for top in stride(from: 0, to: 512, by: height) {
            assembled += cutoutPixels(try EditRecipeRenderer.renderResult(
                source, recipe: recipe, rows: top..<min(top + height, 512)).image)
        }
        #expect(assembled == bytes)
    }
}

@Test(.timeLimit(.minutes(2)))
func issue992RenderResultWithoutCutoutsKeepsLegacyPixelsAndRejectsInvalidStrips() throws {
    let source = cutoutImage(["ABCD", "EFGH", "IJKL"])
    let identity = try EditRecipeRenderer.renderResult(source, recipe: .identity)
    #expect(cutoutRows(identity.image) == ["ABCD", "EFGH", "IJKL"])
    #expect(identity.seams.isEmpty)
    let slice = try EditRecipeRenderer.renderResult(source, recipe: .identity, rows: 1..<3)
    #expect(cutoutRows(slice.image) == ["EFGH", "IJKL"])
    #expect(throws: AnnotationFlattener.Failure.contextUnavailable) {
        try EditRecipeRenderer.renderResult(source, recipe: .identity, rows: 3..<4)
    }
    var cut = EditRecipe()
    _ = try cut.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 3)
    #expect(throws: AnnotationFlattener.Failure.contextUnavailable) {
        try EditRecipeRenderer.renderResult(source, recipe: cut, rows: 2..<3)
    }
}

@Test(.timeLimit(.minutes(2)), arguments: 0..<8)
func issue992CutoutCropOrientationAndStripsUseSourceBuiltPixels(_ index: Int) throws {
    let sourceRows = ["ABCDE", "FGHIJ", "KLMNO", "PQRST"]
    let source = cutoutImage(sourceRows)
    let orientation = Orientation.allCases[index]
    var oriented = sourceRows.map(Array.init)
    if orientation.isMirrored { oriented = oriented.map { Array($0.reversed()) } }
    for _ in 0..<orientation.quarterTurns {
        oriented = (0..<oriented[0].count).map { x in oriented.reversed().map { $0[x] } }
    }
    var recipe = EditRecipe(orientation: orientation)
    let size = orientation.orientedSize(width: source.width, height: source.height)
    _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: source.width, sourceHeight: source.height)
    let joined = oriented.enumerated().filter { $0.offset != 1 }.map(\.element)
    recipe.crop = CropRect(fromX: 1, fromY: 1, toX: size.width, toY: joined.count,
                           imageWidth: size.width, imageHeight: joined.count)
    let expectedRows = joined.dropFirst().map { String($0.dropFirst()) }
    let expected = cutoutPixels(cutoutImage(expectedRows))
    let whole = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    #expect(cutoutPixels(whole.image) == expected)
    for stripHeight in [1, 256, whole.image.height] {
        var assembled: [UInt8] = []
        for top in stride(from: 0, to: whole.image.height, by: stripHeight) {
            assembled += cutoutPixels(try EditRecipeRenderer.renderResult(
                source, recipe: recipe, rows: top..<min(top + stripHeight, whole.image.height)).image)
        }
        #expect(assembled == expected)
    }
}

private func cutoutP3Rows(_ rows: [Int], columns: [Int], bits: Int, space: CGColorSpace) -> CGImage {
    let maxChannel = bits == 8 ? 255 : 65535
    var bytes: [UInt8] = []
    for row in rows { for column in columns {
        let alpha = maxChannel * (9 - row) / 10 - column * (bits == 8 ? 3 : 700)
        let channels = [alpha / 5 + row * (bits == 8 ? 2 : 500), alpha / 3,
                        alpha / 2 - column * (bits == 8 ? 2 : 500), alpha]
        for channel in channels {
            if bits == 8 { bytes.append(UInt8(channel)) }
            else {
                bytes.append(UInt8(channel & 255))
                bytes.append(UInt8(channel >> 8))
            }
        }
    } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                            (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
    return CGImage(width: columns.count, height: rows.count, bitsPerComponent: bits, bitsPerPixel: bits * 4,
                   bytesPerRow: columns.count * bits / 2, space: space, bitmapInfo: info,
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cutoutP3Bytes(_ image: CGImage, bits: Int, space: CGColorSpace) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * bits / 2)
    bytes.withUnsafeMutableBytes { buffer in
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue |
                                (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0))
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                bitsPerComponent: bits, bytesPerRow: image.width * bits / 2,
                                space: space, bitmapInfo: info.rawValue)!
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

@Test(.timeLimit(.minutes(2)), arguments: [8, 16])
func issue992CutoutP3RowsDepthAndAlphaMatchIndependentFixture(_ bits: Int) throws {
    let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
    let source = cutoutP3Rows([0, 1, 2, 3, 4], columns: [0, 1, 2, 3], bits: bits, space: p3)
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 1, bottom: 2, sourceWidth: 4, sourceHeight: 5)
    recipe.crop = CropRect(fromX: 1, fromY: 0, toX: 4, toY: 3, imageWidth: 4, imageHeight: 4)
    let result = try EditRecipeRenderer.renderResult(source, recipe: recipe)
    let expected = cutoutP3Rows([0, 2, 3], columns: [1, 2, 3], bits: bits, space: p3)
    #expect(result.image.bitsPerComponent == bits)
    #expect(result.image.colorSpace?.name == p3.name)
    #expect(result.image.alphaInfo == .premultipliedLast)
    #expect(cutoutP3Bytes(result.image, bits: bits, space: p3) == cutoutP3Bytes(expected, bits: bits, space: p3))
}
