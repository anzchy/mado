import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

private func cutoutPreview(rows: Int) -> CGImage {
    var bytes: [UInt8] = []
    for y in 0..<rows {
        bytes.append(contentsOf: [UInt8(20 + y * 20), UInt8(30 + y * 10), UInt8(40 + y * 5), 255])
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: 1, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

private func cutoutPreviewRed(_ image: CGImage?) -> [UInt8] {
    guard let image else { return [] }
    var bytes = [UInt8](repeating: 0, count: image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: 1, height: image.height,
                                bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: image.height))
    }
    return stride(from: 0, to: bytes.count, by: 4).map { bytes[$0] }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutCanvasMapsRemovedRowsOutwardAndUsesJoinedSize() async throws {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
    canvas.install(DecodedImage(image: cutoutPreview(rows: 6),
                                sourcePixelSize: CGSize(width: 1, height: 12)))
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 3, bottom: 5, sourceWidth: 1, sourceHeight: 12)
    session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(cutoutPreviewRed(canvas.backdropFrame.image) == [20, 80, 100, 120])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 1, height: 10))
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutCanvasRenderFailureBlocksRecognition() async throws {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
    canvas.install(DecodedImage(image: cutoutPreview(rows: 6),
                                sourcePixelSize: CGSize(width: 1, height: 12)))
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 3, bottom: 5, sourceWidth: 1, sourceHeight: 12)
    session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
    canvas.renderRecipe = { _, _ in throw AnnotationFlattener.Failure.contextUnavailable }
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(canvas.currentRecognitionInput == nil)
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 1, height: 12))
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutRecognitionInputContainsOnlyJoinedPixels() async throws {
    let scene = StatesScene(width: 400)
    defer { scene.window.close() }
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
    let key = try #require(scene.session.imageLoader.presented?.key)
    let decoded = DecodedImage(image: cutoutPreview(rows: 6),
                               sourcePixelSize: CGSize(width: 1, height: 12),
                               formatIdentifier: "public.png", revision: key.revision, itemID: key.itemID)
    scene.canvas.install(decoded)
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 3, bottom: 5, sourceWidth: 1, sourceHeight: 12)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation, recipe: recipe)
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    let input = try #require(scene.canvas.currentRecognitionInput)
    #expect(cutoutPreviewRed(input.image) == [20, 80, 100, 120])
    scene.canvas.renderRecipe = { _, _ in throw AnnotationFlattener.Failure.contextUnavailable }
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(scene.canvas.currentRecognitionInput == nil)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutCanvasMapsCropAfterBandInJoinedCoordinates() async throws {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
    canvas.install(DecodedImage(image: cutoutPreview(rows: 6),
                                sourcePixelSize: CGSize(width: 1, height: 12)))
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 3, bottom: 5, sourceWidth: 1, sourceHeight: 12)
    recipe.crop = CropRect(fromX: 0, fromY: 4, toX: 1, toY: 8,
                           imageWidth: 1, imageHeight: 10)
    session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(cutoutPreviewRed(canvas.backdropFrame.image) == [80, 100])
    #expect(canvas.backdropFrame.sourceSize == CGSize(width: 1, height: 4))
}

@Suite(.serialized) struct Issue992CutoutPreviewRoundingTests {
@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutPreviewKeepsLargestFractionalOverlapPixel() async throws {
    _ = NSApplication.shared
    let cases: [(full: Int, preview: Int, bands: [(Int, Int)], crop: (Int, Int)?, red: UInt8)] = [
        (4, 3, [(0, 1), (2, 3)], nil, 60),
        (5, 3, [(0, 2), (3, 5)], nil, 40),
        (4, 3, [(0, 1), (2, 3)], (0, 1), 40),
        (100, 2, [(1, 99)], nil, 20)
    ]
    for item in cases {
        let session = ViewerSession()
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
        canvas.install(DecodedImage(image: cutoutPreview(rows: item.preview),
                                    sourcePixelSize: CGSize(width: 1, height: item.full)))
        var recipe = EditRecipe()
        for (top, bottom) in item.bands {
            _ = try recipe.addCutout(top: top, bottom: bottom, sourceWidth: 1, sourceHeight: item.full)
        }
        if let crop = item.crop {
            let height = recipe.joinedSize(sourceWidth: 1, sourceHeight: item.full).height
            recipe.crop = CropRect(fromX: 0, fromY: crop.0, toX: 1, toY: crop.1,
                                   imageWidth: 1, imageHeight: height)
        }
        session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
        canvas.refreshEditRecipe()
        await canvas.waitForRecipeRenders()
        #expect(cutoutPreviewRed(canvas.backdropFrame.image) == [item.red], "full=\(item.full) crop=\(String(describing: item.crop))")
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutPreviewRetainsBestRowWhenRoundingCoversAll() async throws {
    _ = NSApplication.shared
    for bands in [[(1, 99)], [(1, 49), (49, 99)], [(0, 80)], [(20, 100)]] {
        let session = ViewerSession()
        let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
        canvas.install(DecodedImage(image: cutoutPreview(rows: 2),
                                    sourcePixelSize: CGSize(width: 1, height: 100)))
        var recipe = EditRecipe()
        for (top, bottom) in bands {
            _ = try recipe.addCutout(top: top, bottom: bottom, sourceWidth: 1, sourceHeight: 100)
        }
        session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
        canvas.refreshEditRecipe()
        await canvas.waitForRecipeRenders()
        #expect(canvas.backdropFrame.image?.height == 1)
        #expect(canvas.currentRecognitionInput == nil) // no presented source identity
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue992CutoutPreviewRetainsThinCropRow() async throws {
    _ = NSApplication.shared
    let session = ViewerSession()
    let canvas = CanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 200), session: session)
    canvas.install(DecodedImage(image: cutoutPreview(rows: 2),
                                sourcePixelSize: CGSize(width: 1, height: 100)))
    var recipe = EditRecipe()
    _ = try recipe.addCutout(top: 0, bottom: 49, sourceWidth: 1, sourceHeight: 100)
    _ = try recipe.addCutout(top: 51, bottom: 100, sourceWidth: 1, sourceHeight: 100)
    recipe.crop = CropRect(fromX: 0, fromY: 0, toX: 1, toY: 2,
                           imageWidth: 1, imageHeight: 2)
    session.editRecipeState = EditRecipeState(generation: session.imageLoader.generation, recipe: recipe)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(canvas.backdropFrame.image?.height == 1)
}
}
