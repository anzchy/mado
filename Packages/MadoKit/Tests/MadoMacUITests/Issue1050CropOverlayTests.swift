import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

@MainActor private func cropOverlayScene(source: CGSize = CGSize(width: 4, height: 3),
                                          preview: CGSize = CGSize(width: 4, height: 3)) async -> StatesScene {
    let scene = StatesScene(width: 400)
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
    let pixels = Data(repeating: 255, count: Int(preview.width * preview.height) * 4)
    let provider = CGDataProvider(data: pixels as CFData)!
    let image = CGImage(width: Int(preview.width), height: Int(preview.height), bitsPerComponent: 8,
        bitsPerPixel: 32, bytesPerRow: Int(preview.width) * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    scene.canvas.install(DecodedImage(image: image, sourcePixelSize: source, formatIdentifier: "public.png"))
    return scene
}

private func overlayRect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> CropRect {
    CropRect(fromX: x, fromY: y, toX: x + width, toY: y + height,
             imageWidth: 4, imageHeight: 4)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1MapsAllEightOrientedFullSourceBoxes() async {
    // Literal 4×3 ABCD/EFGH/IJKL oracle from the #1050 brief; output pixels are covered by the model tests.
    let cases: [(Bool, Int, CGSize, (Int, Int, Int, Int))] = [
        (false, 0, CGSize(width: 4, height: 3), (1, 0, 3, 2)),
        (false, 1, CGSize(width: 3, height: 4), (1, 1, 2, 3)),
        (false, 2, CGSize(width: 4, height: 3), (0, 1, 3, 2)),
        (false, 3, CGSize(width: 3, height: 4), (0, 0, 2, 3)),
        (true, 0, CGSize(width: 4, height: 3), (0, 0, 3, 2)),
        (true, 1, CGSize(width: 3, height: 4), (1, 0, 2, 3)),
        (true, 2, CGSize(width: 4, height: 3), (1, 1, 3, 2)),
        (true, 3, CGSize(width: 3, height: 4), (0, 1, 2, 3)),
    ]
    for (mirror, turns, size, box) in cases {
        let scene = await cropOverlayScene()
        scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
            recipe: EditRecipe(orientation: Orientation(quarterTurns: turns, isMirrored: mirror)))
        scene.canvas.refreshEditRecipe()
        await scene.canvas.waitForRecipeRenders()
        #expect(scene.canvas.backdropFrame.sourceSize == size)
        #expect((try? scene.canvas.beginInternalCrop()) == true)
        let transform = scene.canvas.backdropFrame.transform
        let start = transform.imageToView(CGPoint(x: box.0, y: box.1))
        let end = transform.imageToView(CGPoint(x: box.0 + box.2, y: box.1 + box.3))
        #expect((try? scene.canvas.selectInternalCrop(from: start, to: end)) == true)
        #expect(scene.session.pendingCrop == CropRect(fromX: box.0, fromY: box.1,
            toX: box.0 + box.2, toY: box.1 + box.3,
            imageWidth: Int(size.width), imageHeight: Int(size.height)))
        let projected = try? scene.canvas.internalCropRect()
        #expect(abs((projected?.minX ?? -1000) - start.x) <= 0.5)
        #expect(abs((projected?.maxX ?? -1000) - end.x) <= 0.5)
        #expect(abs((projected?.minY ?? -1000) - start.y) <= 0.5)
        #expect(abs((projected?.maxY ?? -1000) - end.y) <= 0.5)
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1SecondCropUsesFullOffsetAcrossReducedPreviewAndViewChanges() async {
    let scene = await cropOverlayScene(source: CGSize(width: 16, height: 12),
                                       preview: CGSize(width: 8, height: 6))
    let first = CropRect(fromX: 4, fromY: 2, toX: 12, toY: 10, imageWidth: 16, imageHeight: 12)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: first))
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(scene.canvas.backdropFrame.sourceSize == CGSize(width: 8, height: 8))
    #expect(scene.canvas.backdropFrame.image?.width == 4)
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    for (start, end, expected) in [
        (CGPoint(x: 1, y: 2), CGPoint(x: 5, y: 7), (5, 4, 4, 5)),
        (CGPoint(x: 5, y: 7), CGPoint(x: 1, y: 2), (5, 4, 4, 5)),
        (CGPoint(x: -9, y: -3), CGPoint(x: 99, y: 99), (4, 2, 8, 8)),
        (CGPoint(x: 8, y: 8), CGPoint(x: 8, y: 8), (11, 9, 1, 1)),
    ] {
        let t = scene.canvas.backdropFrame.transform
        #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(start),
                                                     to: t.imageToView(end))) == true)
        #expect(scene.session.pendingCrop == CropRect(fromX: expected.0, fromY: expected.1,
            toX: expected.0 + expected.2, toY: expected.1 + expected.3,
            imageWidth: 16, imageHeight: 12))
    }
    let t = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 2)),
                                                 to: t.imageToView(CGPoint(x: 5, y: 7)))) == true)
    let selected = scene.session.pendingCrop
    scene.canvas.magnify(by: 0.37, at: CGPoint(x: 170, y: 130))
    scene.canvas.setFrameSize(CGSize(width: 520, height: 420))
    #expect(scene.session.pendingCrop == selected)
    let next = scene.canvas.backdropFrame.transform
    let projected = try? scene.canvas.internalCropRect()
    #expect(abs((projected?.minX ?? -1000) - next.imageToView(CGPoint(x: 1, y: 2)).x) <= 0.5)
    #expect(abs((projected?.maxY ?? -1000) - next.imageToView(CGPoint(x: 5, y: 7)).y) <= 0.5)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1DraftCancelConfirmUndoAndStaleFrame() async {
    let scene = await cropOverlayScene()
    let undo = scene.window.undoManager!
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    #expect(scene.session.pendingCrop == nil)
    #expect((try? scene.canvas.confirmInternalCrop(undoManager: undo)) == false)
    #expect(!scene.session.hasCropDraft && !undo.canUndo)
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let t = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: t.imageToView(CGPoint(x: 4, y: 2)))) == true)
    #expect(!undo.canUndo)
    try? scene.canvas.cancelInternalCrop()
    #expect(scene.session.pendingCrop == nil && scene.session.editRecipe == .identity && !undo.canUndo)
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    #expect(scene.session.pendingCrop == nil)
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: t.imageToView(CGPoint(x: 4, y: 2)))) == true)
    #expect((try? scene.canvas.confirmInternalCrop(undoManager: undo)) == true)
    #expect(scene.session.editRecipe.crop == CropRect(fromX: 1, fromY: 0, toX: 4, toY: 2,
                                                      imageWidth: 4, imageHeight: 3))
    undo.undo()
    #expect(scene.session.editRecipe == .identity)
    undo.redo()
    #expect(scene.session.editRecipe.crop?.x == 1)
    await scene.canvas.waitForRecipeRenders()
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    scene.canvas.beginOpening()
    #expect((try? scene.canvas.internalCropRect()) == nil)
    #expect((try? scene.canvas.selectInternalCrop(from: .zero, to: CGPoint(x: 4, y: 2))) != true)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1HalfPixelTiesAndBackingScaleKeepLiteralPixels() async {
    let scene = await cropOverlayScene(source: CGSize(width: 16, height: 12),
                                       preview: CGSize(width: 8, height: 6))
    let base = scene.canvas.backdropFrame
    for backing in [1.0, 2.0] {
        let transform = CanvasTransform(backingScale: backing, zoom: 1.25,
                                        origin: CGPoint(x: 30.25, y: 40.5))
        let frame = CanvasBackdropFrame(image: base.image, sourceSize: base.sourceSize,
            transform: transform, canvasSize: scene.canvas.bounds.size,
            background: base.background, generation: base.generation)
        let start = transform.imageToView(CGPoint(x: 0.5, y: 2.5))
        let end = transform.imageToView(CGPoint(x: 3.5, y: 5.5))
        let rect = ViewerCropOverlay.rectangle(from: start, to: end, frame: frame,
            existing: nil, orientedSize: CGSize(width: 16, height: 12))
        #expect(rect == CropRect(fromX: 1, fromY: 3, toX: 4, toY: 6,
                                 imageWidth: 16, imageHeight: 12))
        let view = ViewerCropOverlay.projected(rect, frame: frame, existing: nil)
        #expect(abs(view.minX - transform.imageToView(CGPoint(x: 1, y: 3)).x) <= 1 / backing)
        #expect(abs(view.maxY - transform.imageToView(CGPoint(x: 4, y: 6)).y) <= 1 / backing)
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1AnnotateAndRemovalRetireDraftPermanently() async {
    let scene = await cropOverlayScene()
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let t = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: t.imageToView(CGPoint(x: 4, y: 2)))) == true)
    #expect((try? scene.canvas.internalCropRect()) != nil)
    scene.session.annotateMode = AnnotateModeState(itemID: nil, fileURL: scene.session.imageLoader.fileURL)
    #expect((try? scene.canvas.internalCropRect()) == nil)
    scene.session.annotateMode = nil
    #expect((try? scene.canvas.internalCropRect()) == nil)
    #expect((try? scene.canvas.selectInternalCrop(from: .zero, to: CGPoint(x: 2, y: 2))) != true)
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    scene.canvas.removeFromSuperview()
    #expect((try? scene.canvas.internalCropRect()) == nil)
    #expect((try? scene.canvas.selectInternalCrop(from: .zero, to: CGPoint(x: 2, y: 2))) != true)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1OverlayStrokeFollowsRenderedPixelEdges() async throws {
    let scene = await cropOverlayScene()
    scene.canvas.magnify(by: log(20), at: CGPoint(x: 200, y: 150))
    #expect(try scene.canvas.beginInternalCrop())
    let t = scene.canvas.backdropFrame.transform
    #expect(try scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 0)),
                                               to: t.imageToView(CGPoint(x: 3, y: 2))))
    let projected = try #require(try scene.canvas.internalCropRect())
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
        pixelsWide: Int(scene.canvas.bounds.width), pixelsHigh: Int(scene.canvas.bounds.height),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = scene.canvas.bounds.size
    scene.canvas.cacheDisplay(in: scene.canvas.bounds, to: rep)
    let middle = Int(projected.minY + 12)
    func strokeNear(_ edge: CGFloat) -> Bool {
        let center = Int(edge.rounded())
        return ((center - 1)...(center + 1)).contains { x in
            guard let color = rep.colorAt(x: x, y: middle)?.usingColorSpace(.deviceRGB) else { return false }
            return min(color.redComponent, color.greenComponent, color.blueComponent) < 0.9
        }
    }
    // At most one bitmap/backing pixel from each independently projected image-pixel boundary.
    #expect(strokeNear(t.imageToView(CGPoint(x: 1, y: 1)).x))
    #expect(strokeNear(t.imageToView(CGPoint(x: 3, y: 1)).x))
}

private enum OverlayRenderFailure: Error { case intentional }

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1RenderFailureRetiresSelectionInsteadOfDrawingOnFallback() async {
    let scene = await cropOverlayScene()
    let crop = CropRect(fromX: 1, fromY: 0, toX: 4, toY: 2, imageWidth: 4, imageHeight: 3)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: crop))
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let t = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(.zero),
                                                 to: t.imageToView(CGPoint(x: 2, y: 2)))) == true)
    scene.canvas.recipeRenderFailed = { _ in }
    scene.canvas.renderRecipe = { _, _ in throw OverlayRenderFailure.intentional }
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect((try? scene.canvas.internalCropRect()) == nil)
    #expect(scene.session.pendingCrop == nil)
    #expect((try? scene.canvas.selectInternalCrop(from: .zero, to: CGPoint(x: 2, y: 2))) != true)
}

private let mediumRows = ["ABCDEFG", "HIJKLMN", "OPQRSTU", "VWXYZab", "cdefghi"]
private let mediumLetters = Array(mediumRows.joined())

private func mediumImage() -> CGImage {
    var bytes: [UInt8] = []
    for i in 0..<35 {
        bytes.append(UInt8(10 + i * 5))
        bytes.append(UInt8(20 + i * 3))
        bytes.append(UInt8(30 + i * 2))
        bytes.append(255)
    }
    return CGImage(width: 7, height: 5, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 28, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
}

private func mediumDecodedRows(_ image: CGImage?) -> [String] {
    guard let image else { return [] }
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let p = (y * image.width + x) * 4
            return mediumLetters.first { letter in
                let i = mediumLetters.firstIndex(of: letter)!
                return Array(bytes[p..<p + 4]) == [UInt8(10 + i * 5), UInt8(20 + i * 3), UInt8(30 + i * 2), 255]
            } ?? "?"
        })
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1MediumFailedCropFrameRefusesNewDraftThenRecovers() async {
    let scene = await cropOverlayScene(source: CGSize(width: 7, height: 5))
    scene.canvas.install(DecodedImage(image: mediumImage(), sourcePixelSize: CGSize(width: 7, height: 5),
                                      formatIdentifier: "public.png"))
    let first = CropRect(fromX: 2, fromY: 1, toX: 6, toY: 4, imageWidth: 7, imageHeight: 5)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: first))
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == ["JKLM", "QRST", "XYZa"])
    scene.canvas.recipeRenderFailed = { _ in }
    scene.canvas.renderRecipe = { _, _ in throw OverlayRenderFailure.intentional }
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == mediumRows)
    #expect((try? scene.canvas.beginInternalCrop()) == false)
    #expect((try? scene.canvas.selectInternalCrop(from: CGPoint(x: 1, y: 1), to: CGPoint(x: 4, y: 3))) == false)
    #expect(scene.session.pendingCrop == nil && scene.session.editRecipe.crop == first)
    #expect(scene.window.undoManager?.canUndo == false)

    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation, recipe: .identity)
    scene.canvas.refreshEditRecipe()
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let identity = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: identity.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: identity.imageToView(CGPoint(x: 3, y: 2)))) == true)
    #expect(scene.session.pendingCrop == CropRect(fromX: 1, fromY: 0, toX: 3, toY: 2,
                                                  imageWidth: 7, imageHeight: 5))
    try? scene.canvas.cancelInternalCrop()

    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: first))
    scene.canvas.renderRecipe = EditRecipeRenderer.render
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == ["JKLM", "QRST", "XYZa"])
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let cropped = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: cropped.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: cropped.imageToView(CGPoint(x: 3, y: 2)))) == true)
    #expect(scene.session.pendingCrop == CropRect(fromX: 3, fromY: 1, toX: 5, toY: 3,
                                                  imageWidth: 7, imageHeight: 5))
    #expect((try? scene.canvas.confirmInternalCrop(undoManager: scene.window.undoManager)) == true)
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == ["KL", "RS"])
    scene.window.undoManager?.undo()
    #expect(scene.session.editRecipe.crop == first)
}

@MainActor private final class MediumBackingWindow: NSWindow {
    var imposedBackingScale: CGFloat = 1
    override var backingScaleFactor: CGFloat { imposedBackingScale }
}

@MainActor private func mediumRaster(_ canvas: CanvasView, backing: Int) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
        pixelsWide: Int(canvas.bounds.width) * backing, pixelsHigh: Int(canvas.bounds.height) * backing,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = canvas.bounds.size
    canvas.cacheDisplay(in: canvas.bounds, to: rep)
    return rep
}

private func mediumRGB(_ rep: NSBitmapImageRep, x: Int, y: Int) -> [Int] {
    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return [] }
    return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
}

@MainActor private func mediumAssertRasterEdges(baseline: NSBitmapImageRep,
                                                 selected: NSBitmapImageRep, backing: Int) {
    let row = baseline.pixelsHigh / 2
    let background = mediumRGB(baseline, x: 0, y: row)
    var runs: [(start: Int, width: Int, color: [Int])] = []
    for x in 0..<baseline.pixelsWide {
        let color = mediumRGB(baseline, x: x, y: row)
        if let last = runs.indices.last, runs[last].color == color { runs[last].width += 1 }
        else { runs.append((x, 1, color)) }
    }
    let imageRuns = runs.filter { $0.color != background && $0.width >= 8 * backing }
    #expect(imageRuns.count == 4, "four literal rendered source-pixel color bands must be visible")
    guard imageRuns.count == 4 else { return }
    let edges = [imageRuns[1].start, imageRuns[3].start]
    let changed = (0..<baseline.pixelsWide).filter { x in
        let before = mediumRGB(baseline, x: x, y: row)
        let after = mediumRGB(selected, x: x, y: row)
        return zip(before, after).contains { abs($0 - $1) >= 8 }
    }
    #expect(!changed.isEmpty)
    let untouchedInterior = (edges[0] + 6 * backing)..<(edges[1] - 6 * backing)
    #expect(untouchedInterior.allSatisfy { !changed.contains($0) },
            "the selected image interior stays unchanged between its source-pixel edges")
    let imageLimits = (imageRuns[0].start - 5 * backing)...(imageRuns[3].start + imageRuns[3].width + 5 * backing)
    #expect(changed.allSatisfy { imageLimits.contains($0) },
            "dimming and handles stay on the image and its five-point handle fringe")
    for edge in edges {
        #expect(changed.contains { abs($0 - edge) <= 1 })
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1MediumLiveOneAndTwoBackingRasterTracksImageEdges() async throws {
    let scene = await cropOverlayScene(source: CGSize(width: 7, height: 5))
    scene.canvas.install(DecodedImage(image: mediumImage(), sourcePixelSize: CGSize(width: 7, height: 5),
                                      formatIdentifier: "public.png"))
    let crop = CropRect(fromX: 2, fromY: 1, toX: 6, toY: 4, imageWidth: 7, imageHeight: 5)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: crop))
    scene.canvas.refreshEditRecipe()
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == ["JKLM", "QRST", "XYZa"])
    let window = MediumBackingWindow(contentRect: NSRect(x: 0, y: 0, width: 180, height: 140),
                                     styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scene.canvas
    defer { window.close() }
    scene.canvas.setFrameSize(NSSize(width: 180, height: 140))
    window.imposedBackingScale = 1
    scene.canvas.viewDidChangeBackingProperties()
    scene.canvas.magnify(by: log(20), at: CGPoint(x: 90, y: 70))
    #expect(scene.canvas.backdropFrame.transform.backingScale == 1)
    let baseline1 = try mediumRaster(scene.canvas, backing: 1)
    #expect(try scene.canvas.beginInternalCrop())
    let transform = scene.canvas.backdropFrame.transform
    #expect(try scene.canvas.selectInternalCrop(from: transform.imageToView(CGPoint(x: 1, y: 0)),
                                               to: transform.imageToView(CGPoint(x: 3, y: 2))))
    #expect(scene.session.pendingCrop == CropRect(fromX: 3, fromY: 1, toX: 5, toY: 3,
                                                  imageWidth: 7, imageHeight: 5))
    let overlay1 = try mediumRaster(scene.canvas, backing: 1)
    mediumAssertRasterEdges(baseline: baseline1, selected: overlay1, backing: 1)

    window.imposedBackingScale = 2
    window.setContentSize(NSSize(width: 200, height: 160))
    scene.canvas.setFrameSize(NSSize(width: 200, height: 160))
    scene.canvas.viewDidChangeBackingProperties()
    #expect(scene.canvas.backdropFrame.transform.backingScale == 2)
    #expect(scene.session.pendingCrop?.x == 3)
    let overlay2 = try mediumRaster(scene.canvas, backing: 2)
    try scene.canvas.cancelInternalCrop()
    let baseline2 = try mediumRaster(scene.canvas, backing: 2)
    mediumAssertRasterEdges(baseline: baseline2, selected: overlay2, backing: 2)
}

private actor MediumStaleRenderGate {
    private var firstEntered = false
    private var entryWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var calls = 0

    func waitForFirst() async {
        if firstEntered { return }
        await withCheckedContinuation { entryWaiter = $0 }
    }

    func releaseFirst() { releaseWaiter?.resume(); releaseWaiter = nil }

    func execute(_ work: @escaping @Sendable () throws -> CGImage) async throws -> CGImage {
        calls += 1
        if calls == 1 {
            await withCheckedContinuation { continuation in
                releaseWaiter = continuation
                firstEntered = true
                entryWaiter?.resume()
                entryWaiter = nil
            }
            throw OverlayRenderFailure.intentional
        }
        return try work()
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050B1MediumStaleFailureCannotDisableNewSuccessfulCrop() async {
    let scene = await cropOverlayScene(source: CGSize(width: 7, height: 5))
    scene.canvas.install(DecodedImage(image: mediumImage(), sourcePixelSize: CGSize(width: 7, height: 5),
                                      formatIdentifier: "public.png"))
    let gate = MediumStaleRenderGate()
    scene.canvas.recipeRenderExecutor = { work in try await gate.execute(work) }
    scene.canvas.recipeRenderFailed = { _ in }
    let oldCrop = CropRect(fromX: 1, fromY: 0, toX: 5, toY: 3, imageWidth: 7, imageHeight: 5)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: oldCrop))
    scene.canvas.refreshEditRecipe()
    await gate.waitForFirst()
    let newCrop = CropRect(fromX: 2, fromY: 1, toX: 6, toY: 4, imageWidth: 7, imageHeight: 5)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: newCrop))
    scene.canvas.refreshEditRecipe()
    await gate.releaseFirst()
    await scene.canvas.waitForRecipeRenders()
    #expect(mediumDecodedRows(scene.canvas.backdropFrame.image) == ["JKLM", "QRST", "XYZa"])
    #expect((try? scene.canvas.beginInternalCrop()) == true)
    let t = scene.canvas.backdropFrame.transform
    #expect((try? scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 1, y: 0)),
                                                 to: t.imageToView(CGPoint(x: 3, y: 2)))) == true)
    #expect(scene.session.pendingCrop == CropRect(fromX: 3, fromY: 1, toX: 5, toY: 3,
                                                  imageWidth: 7, imageHeight: 5))
}
