import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

private func cropPreview(width: Int, height: Int) -> CGImage {
    var pixels: [UInt8] = []
    for y in 0..<height {
        for x in 0..<width { pixels.append(contentsOf: cropColor(x: x, y: y)) }
    }
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cropFullDetail(width: Int, height: Int) -> CGImage {
    let provider = CGDataProvider(data: Data(repeating: 255, count: width * height * 4) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cropColor(x: Int, y: Int) -> [UInt8] {
    [UInt8(20 + x * 17), UInt8(30 + y * 23), UInt8(60 + x + y), 255]
}

private func cropPixels(_ image: CGImage?) -> [[UInt8]] {
    guard let image else { return [] }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return stride(from: 0, to: pixels.count, by: 4).map { Array(pixels[$0..<$0 + 4]) }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CanvasMapsFullSourceCropToReducedPreviewAtMultipleZooms() async {
    _ = NSApplication.shared
    for divisor in [2, 4] {
        let session = ViewerSession()
        let width = 16 / divisor, height = 12 / divisor
        let preview = cropPreview(width: width, height: height)
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
        var requested = 0
        canvas.onResolutionNeeded = { requested = $0 }
        canvas.install(DecodedImage(image: preview, sourcePixelSize: CGSize(width: 16, height: 12)))
        session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation,
            recipe: EditRecipe(crop: CropRect(fromX: 8, fromY: 4, toX: 16, toY: 12,
                                              imageWidth: 16, imageHeight: 12)))
        for zoom in [0.0, 0.6] {
            if zoom > 0 { canvas.magnify(by: zoom, at: CGPoint(x: 150, y: 100)) }
            canvas.refreshEditRecipe()
            await canvas.waitForRecipeRenders()
            var expected: [[UInt8]] = []
            for y in (4 / divisor)..<height {
                for x in (8 / divisor)..<width { expected.append(cropColor(x: x, y: y)) }
            }
            #expect(cropPixels(canvas.backdropFrame.image) == expected)
            #expect(canvas.backdropFrame.sourceSize == CGSize(width: 8, height: 8))
            if zoom > 0 {
                #expect(requested == 16, "detail decode must cover the full source behind the crop")
            }
        }
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CanvasCropFitUsesOrientedCropDimensions() async {
    _ = NSApplication.shared
    for turns in [0, 1] {
        let session = ViewerSession()
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
        canvas.install(DecodedImage(image: cropPreview(width: 8, height: 6),
                                    sourcePixelSize: CGSize(width: 16, height: 12)))
        let oriented = turns == 0 ? (16, 12) : (12, 16)
        let crop = CropRect(fromX: 2, fromY: 2, toX: 6, toY: 10,
                            imageWidth: oriented.0, imageHeight: oriented.1)
        session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation,
            recipe: EditRecipe(orientation: Orientation(quarterTurns: turns), crop: crop))
        canvas.refreshEditRecipe()
        await canvas.waitForRecipeRenders()
        #expect(canvas.backdropFrame.sourceSize == CGSize(width: 4, height: 8))
        #expect(canvas.backdropFrame.transform.zoom == CanvasTransform.fitted(
            source: CGSize(width: 4, height: 8), viewport: canvas.bounds.size, backingScale: 1).zoom)
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CanvasSmallCropRequestsFullSourceDetailImmediatelyAfterFit() async {
    _ = NSApplication.shared
    for turns in [0, 1] {
        let session = ViewerSession()
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
        var requests: [Int] = []
        canvas.onResolutionNeeded = { requests.append($0) }
        canvas.install(DecodedImage(image: cropPreview(width: 8, height: 6),
                                    sourcePixelSize: CGSize(width: 1600, height: 1200)))
        #expect(requests.allSatisfy { $0 < 1600 })
        requests.removeAll()

        let orientedSize = turns == 0 ? (1600, 1200) : (1200, 1600)
        let crop = CropRect(fromX: 400, fromY: 300, toX: 600, toY: 450,
                            imageWidth: orientedSize.0, imageHeight: orientedSize.1)
        session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation,
            recipe: EditRecipe(orientation: Orientation(quarterTurns: turns), crop: crop))
        canvas.refreshEditRecipe()
        await canvas.waitForRecipeRenders()

        #expect(canvas.backdropFrame.sourceSize == CGSize(width: 200, height: 150))
        #expect(canvas.backdropFrame.transform.zoom == CanvasTransform.fitted(
            source: CGSize(width: 200, height: 150), viewport: canvas.bounds.size, backingScale: 1).zoom)
        #expect(requests == [1600], "fit must immediately request the complete 1600-pixel source edge")

        canvas.install(DecodedImage(image: cropFullDetail(width: 1600, height: 1200),
                                    sourcePixelSize: CGSize(width: 1600, height: 1200)))
        await canvas.waitForRecipeRenders()
        #expect(canvas.backdropFrame.image?.width == 200)
        #expect(canvas.backdropFrame.image?.height == 150)
        #expect(requests == [1600, 1600], "a sufficient detail frame may report demand once, then settles")

        canvas.showFailure()
        canvas.synchronizeViewport()
        #expect(requests == [1600, 1600], "a failed or empty canvas has no detail demand")
    }
}
