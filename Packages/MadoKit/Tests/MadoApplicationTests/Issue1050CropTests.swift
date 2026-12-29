import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import MadoCore
@testable import MadoApplication
import MadoInfrastructure

// #1050 / P5-03 / EDIT-02. Coordinates and expected pixels are literal, independent of the transform code.
private let cropSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let letters = Array("ABCDEFGHIJKL")
private let sourceRows = ["ABCD", "EFGH", "IJKL"]

private func cropImage(_ rows: [String] = sourceRows) -> CGImage {
    let width = rows[0].count, height = rows.count
    let bytes = rows.flatMap { row in row.flatMap { letter -> [UInt8] in
        let index = letters.firstIndex(of: letter)!
        return [UInt8(12 + index * 19), UInt8(201 - index * 13), UInt8(23 + index * 17), 255]
    } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: cropSpace,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cropRows(_ image: CGImage) -> [String] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: cropSpace,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let offset = (y * image.width + x) * 4
            let color = Array(bytes[offset..<offset + 4])
            return letters.first { letter in
                let index = letters.firstIndex(of: letter)!
                return color == [UInt8(12 + index * 19), UInt8(201 - index * 13), UInt8(23 + index * 17), 255]
            } ?? "?"
        })
    }
}

private let cropOracle: [(Orientation, Int, Int, Int, Int, [String])] = [
    (.init(quarterTurns: 0), 1, 0, 3, 2, ["BCD", "FGH"]),
    (.init(quarterTurns: 1), 1, 1, 2, 3, ["FB", "GC", "HD"]),
    (.init(quarterTurns: 2), 0, 1, 3, 2, ["HGF", "DCB"]),
    (.init(quarterTurns: 3), 0, 0, 2, 3, ["DH", "CG", "BF"]),
    (.init(quarterTurns: 0, isMirrored: true), 0, 0, 3, 2, ["DCB", "HGF"]),
    (.init(quarterTurns: 1, isMirrored: true), 1, 0, 2, 3, ["HD", "GC", "FB"]),
    (.init(quarterTurns: 2, isMirrored: true), 1, 1, 3, 2, ["FGH", "BCD"]),
    (.init(quarterTurns: 3, isMirrored: true), 0, 1, 2, 3, ["BF", "CG", "DH"]),
]

private func oracleRect(_ index: Int) -> CropRect {
    let (orientation, x, y, width, height, _) = cropOracle[index]
    let size = orientation.orientedSize(width: 4, height: 3)
    return CropRect(fromX: x, fromY: y, toX: x + width, toY: y + height,
                    imageWidth: size.width, imageHeight: size.height)
}

@Test(.timeLimit(.minutes(2)), arguments: 0..<8)
func issue1050CropLiteralOrientedPixels(_ index: Int) throws {
    let (orientation, x, y, width, height, expected) = cropOracle[index]
    let rect = oracleRect(index)
    #expect(rect.x == x && rect.y == y && rect.width == width && rect.height == height)
    let result = try EditRecipeRenderer.render(cropImage(), recipe: EditRecipe(orientation: orientation, crop: rect))
    #expect(result.width == width && result.height == height)
    #expect(cropRows(result) == expected)
}

@Test(.timeLimit(.minutes(2))) func issue1050CropClampsEveryEdgeAndEmptyDrag() {
    let cases: [(Int, Int, Int, Int, Int, Int, Int, Int)] = [
        (4, 2, 1, 0, 1, 0, 3, 2), // reversed
        (2, 1, 2, 1, 2, 1, 1, 1), // equal endpoints
        (-9, -8, 20, 30, 0, 0, 4, 3), // all edges
        (-3, 1, 2, 2, 0, 1, 2, 1), // left
        (2, -4, 3, 2, 2, 0, 1, 2), // top
        (3, 1, 19, 2, 3, 1, 1, 1), // right
        (1, 2, 2, 10, 1, 2, 1, 1), // bottom
        (99, 99, 100, 100, 3, 2, 1, 1), // wholly outside
    ]
    for (a, b, c, d, x, y, width, height) in cases {
        let rect = CropRect(fromX: a, fromY: b, toX: c, toY: d, imageWidth: 4, imageHeight: 3)
        #expect(rect.x == x && rect.y == y && rect.width == width && rect.height == height)
        #expect(rect.x >= 0 && rect.y >= 0 && rect.width >= 1 && rect.height >= 1)
        #expect(rect.x + rect.width <= 4 && rect.y + rect.height <= 3)
    }
    let tall = CropRect(fromX: 7, fromY: 6, toX: -2, toY: -3, imageWidth: 2, imageHeight: 7)
    #expect(tall.x == 0 && tall.y == 0 && tall.width == 2 && tall.height == 6)
}

@Test(.timeLimit(.minutes(2))) func issue1050CropReorientsAllPairsAndDisplayedFlip() throws {
    let base = oracleRect(0)
    for oldIndex in cropOracle.indices {
        for newIndex in cropOracle.indices {
            let old = cropOracle[oldIndex].0, new = cropOracle[newIndex].0
            let moved = oracleRect(oldIndex).transformed(from: old, to: new, sourceWidth: 4, sourceHeight: 3)
            #expect(moved == oracleRect(newIndex), "\(oldIndex) -> \(newIndex)")
            let recipe = try EditRecipe(orientation: old, crop: oracleRect(oldIndex))
                .reorienting(to: new, sourceWidth: 4, sourceHeight: 3)
            #expect(recipe.crop == oracleRect(newIndex))
            #expect(cropRows(try EditRecipeRenderer.render(cropImage(), recipe: recipe)) == cropOracle[newIndex].5)
            #expect(moved.transformed(from: new, to: old, sourceWidth: 4, sourceHeight: 3)
                    == oracleRect(oldIndex))
        }
    }
    let rotated = try EditRecipe(crop: base).reorienting(to: .init(quarterTurns: 1), sourceWidth: 4, sourceHeight: 3)
    let flipped = try rotated.reorienting(to: rotated.orientation.flippedHorizontally(), sourceWidth: 4, sourceHeight: 3)
    #expect(rotated.crop == oracleRect(1))
    #expect(flipped.crop == oracleRect(7))
    #expect(cropRows(try EditRecipeRenderer.render(cropImage(), recipe: flipped)) == ["BF", "CG", "DH"])
}

@Test(.timeLimit(.minutes(2))) func issue1050CropExportMatchesRenderedBox() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mado-1050-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("source.png")
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, cropImage(), nil)
    #expect(CGImageDestinationFinalize(destination))
    let recipe = EditRecipe(orientation: .init(quarterTurns: 1), crop: oracleRect(1))
    let encoded = try ExportEncoder().encode(source: url, recipe: recipe, options: ExportOptions(format: .png))
    let reopened = try #require(CGImageSourceCreateWithData(encoded.data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(reopened, 0, nil))
    #expect(encoded.dimensions.width == 2 && encoded.dimensions.height == 3)
    #expect(image.width == 2 && image.height == 3)
    #expect(cropRows(image) == ["FB", "GC", "HD"])
}
