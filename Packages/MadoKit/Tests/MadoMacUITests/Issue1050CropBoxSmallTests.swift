import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

/// #1050 fix2: small displayed boxes (M1) and accepted pixels over an existing Crop or Cut-out (A3).
@MainActor private func smallBoxScene(_ image: CGImage? = nil) async -> StatesScene {
    let scene = StatesScene(width: 400)
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
    scene.canvas.install(DecodedImage(image: image ?? smallBoxGradient(), sourcePixelSize: CGSize(width: 40, height: 30),
                                      formatIdentifier: "public.png"))
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    return scene
}

private func smallBoxPixel(_ x: Int, _ y: Int) -> [UInt8] { [UInt8(10 + x * 5), UInt8(20 + y * 6), UInt8(x + y), 255] }

private func smallBoxGradient() -> CGImage {
    var source: [UInt8] = []
    for y in 0..<30 { for x in 0..<40 { source.append(contentsOf: smallBoxPixel(x, y)) } }
    return CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 40 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(source) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
}

private func smallBoxBytes(_ image: CGImage) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    bytes.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return bytes
}

@MainActor private func smallBoxMouse(_ canvas: CanvasView, _ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

@MainActor private func smallBoxDrag(_ canvas: CanvasView, from start: CGPoint, by delta: CGPoint) throws {
    canvas.mouseDown(with: try smallBoxMouse(canvas, .leftMouseDown, start))
    let end = CGPoint(x: start.x + delta.x, y: start.y + delta.y)
    canvas.mouseDragged(with: try smallBoxMouse(canvas, .leftMouseDragged, end))
    canvas.mouseUp(with: try smallBoxMouse(canvas, .leftMouseUp, end))
}

/// Points per source pixel on screen.
@MainActor private func smallBoxRatio(_ canvas: CanvasView) -> CGFloat {
    let t = canvas.backdropFrame.transform
    return t.imageToView(CGPoint(x: 1, y: 0)).x - t.imageToView(.zero).x
}

@Suite(.serialized) struct Issue1050CropBoxSmallTests {

/// M1: a handle's target reaches inward at most a quarter of the displayed side, so the inner half always moves the
/// box, and each of the eight handles still resizes it, on an 8×6 pt box, a 30 pt wide box and below 100 %.
@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropBoxSmallBoxMovesAndEveryHandleResizesWithMouse() async throws {
    // (points per source pixel, box x, y, width, height in source pixels)
    let cases: [(CGFloat, Int, Int, Int, Int)] = [
        (1, 16, 12, 8, 6),      // 8×6 pt at 1 pt per pixel
        (1, 5, 5, 30, 20),      // 30 pt wide, 20 pt high
        (0.5, 12, 9, 16, 12),   // below 100 %: 8×6 pt
        (0.5, 4, 4, 30, 22),    // 15×11 pt
        (0.25, 4, 3, 32, 24),   // 8×6 pt, zoom below 100 % also on a 2× backing store
    ]
    for (ratio, x, y, w, h) in cases {
        let scene = await smallBoxScene()
        defer { scene.window.close() }
        let canvas = scene.canvas
        #expect(try canvas.beginInternalCrop())
        let backing = canvas.backdropFrame.transform.backingScale
        canvas.magnify(by: log(Double(ratio) * backing / canvas.backdropFrame.transform.zoom),
                       at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        #expect(abs(smallBoxRatio(canvas) - ratio) < 0.0001, "ratio \(ratio)")
        if ratio == 0.25 { #expect(canvas.backdropFrame.transform.zoom < 1) }
        let t = canvas.backdropFrame.transform
        let from = t.imageToView(CGPoint(x: x, y: y)), to = t.imageToView(CGPoint(x: x + w, y: y + h))
        let label = "box \(w)×\(h) px at \(ratio) pt/px"

        #expect(try canvas.selectInternalCrop(from: from, to: to))
        let rect = try #require(try canvas.internalCropRect())
        #expect(abs(rect.width - CGFloat(w) * ratio) < 0.001 && abs(rect.height - CGFloat(h) * ratio) < 0.001)
        // The inner half moves the box: its centre and points a quarter in from each corner.
        for point in [CGPoint(x: rect.midX, y: rect.midY),
                      CGPoint(x: rect.minX + rect.width / 4, y: rect.minY + rect.height / 4),
                      CGPoint(x: rect.maxX - rect.width / 4, y: rect.maxY - rect.height / 4)] {
            #expect(try canvas.selectInternalCrop(from: from, to: to))
            try smallBoxDrag(canvas, from: point, by: CGPoint(x: 2 * ratio, y: 1 * ratio))
            #expect(scene.session.pendingCrop == CropRect(fromX: x + 2, fromY: y + 1, toX: x + w + 2,
                toY: y + h + 1, imageWidth: 40, imageHeight: 30), "move \(label) from \(point)")
        }
        for handle in ViewerCropOverlay.Drag.handles {
            #expect(try canvas.selectInternalCrop(from: from, to: to))
            let point = ViewerCropOverlay.handlePoint(handle, rect: rect)
            try smallBoxDrag(canvas, from: point, by: CGPoint(x: -2 * ratio, y: -2 * ratio))
            var left = x, top = y, right = x + w, bottom = y + h
            switch handle {
            case .northWest, .west, .southWest: left -= 2
            case .northEast, .east, .southEast: right -= 2
            default: break
            }
            switch handle {
            case .northWest, .north, .northEast: top -= 2
            case .southWest, .south, .southEast: bottom -= 2
            default: break
            }
            #expect(scene.session.pendingCrop == CropRect(fromX: left, fromY: top, toX: right, toY: bottom,
                imageWidth: 40, imageHeight: 30), "\(handle) \(label)")
        }
    }
}

/// A3: over an image that already has a Crop, the accepted output is exactly the source pixels of the box on screen.
@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropBoxAcceptedPixelsOverExistingCropMatchScreenBox() async throws {
    let scene = await smallBoxScene()
    defer { scene.window.close() }
    let canvas = scene.canvas
    let old = CropRect(fromX: 5, fromY: 4, toX: 35, toY: 25, imageWidth: 40, imageHeight: 30)
    scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                    recipe: EditRecipe(crop: old))
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(try canvas.beginInternalCrop())
    canvas.magnify(by: log(4), at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    let t = canvas.backdropFrame.transform
    // Shown pixels (3, 2)…(20, 15) of the 30×21 crop, then moved one pixel right and down with the mouse.
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 3, y: 2)),
                                          to: t.imageToView(CGPoint(x: 20, y: 15))))
    let moved = try #require(try canvas.internalCropRect())
    try smallBoxDrag(canvas, from: CGPoint(x: moved.midX, y: moved.midY),
                     by: CGPoint(x: smallBoxRatio(canvas), y: smallBoxRatio(canvas)))
    let expected = CropRect(fromX: 5 + 4, fromY: 4 + 3, toX: 5 + 21, toY: 4 + 16, imageWidth: 40, imageHeight: 30)
    #expect(scene.session.pendingCrop == expected)
    let screen = try #require(try canvas.internalCropRect())
    #expect(abs(screen.minX - t.imageToView(CGPoint(x: 4, y: 3)).x) < 0.5)
    #expect(abs(screen.minY - t.imageToView(CGPoint(x: 4, y: 3)).y) < 0.5)
    #expect(abs(screen.maxX - t.imageToView(CGPoint(x: 21, y: 16)).x) < 0.5)
    #expect(abs(screen.maxY - t.imageToView(CGPoint(x: 21, y: 16)).y) < 0.5)
    #expect(try canvas.confirmInternalCrop(undoManager: scene.window.undoManager))
    await canvas.waitForRecipeRenders()
    #expect(scene.session.editRecipe.crop == expected)
    let output = try #require(canvas.backdropFrame.image)
    #expect(output.width == 17 && output.height == 13)
    var oracle: [UInt8] = []
    for row in 0..<expected.height { for column in 0..<expected.width {
        oracle.append(contentsOf: smallBoxPixel(expected.x + column, expected.y + row))
    } }
    #expect(smallBoxBytes(output) == oracle)
}

/// A3: over an image with a Cut-out, the accepted output is the box on screen, with the removed rows still removed.
@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropBoxAcceptedPixelsOverCutoutMatchScreenBox() async throws {
    let scene = await smallBoxScene()
    defer { scene.window.close() }
    let canvas = scene.canvas
    let band = try scene.session.addCutout(top: 10, bottom: 15, sourceWidth: 40, sourceHeight: 30,
                                           undoManager: nil, actionName: nil)
    canvas.refreshEditRecipe()
    await canvas.waitForRecipeRenders()
    #expect(try canvas.beginInternalCrop())
    canvas.magnify(by: log(4), at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    let t = canvas.backdropFrame.transform
    // Shown rows 4…16 of the 25-row output span the removed source rows 10…14.
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 5, y: 4)),
                                          to: t.imageToView(CGPoint(x: 20, y: 17))))
    let moved = try #require(try canvas.internalCropRect())
    try smallBoxDrag(canvas, from: CGPoint(x: moved.midX, y: moved.midY),
                     by: CGPoint(x: smallBoxRatio(canvas), y: smallBoxRatio(canvas)))
    let expected = CropRect(fromX: 6, fromY: 5, toX: 21, toY: 18, imageWidth: 40, imageHeight: 25)
    #expect(scene.session.pendingCrop == expected)
    let screen = try #require(try canvas.internalCropRect())
    #expect(abs(screen.minX - t.imageToView(CGPoint(x: 6, y: 5)).x) < 0.5)
    #expect(abs(screen.minY - t.imageToView(CGPoint(x: 6, y: 5)).y) < 0.5)
    #expect(abs(screen.maxX - t.imageToView(CGPoint(x: 21, y: 18)).x) < 0.5)
    #expect(abs(screen.maxY - t.imageToView(CGPoint(x: 21, y: 18)).y) < 0.5)
    #expect(try canvas.confirmInternalCrop(undoManager: scene.window.undoManager))
    await canvas.waitForRecipeRenders()
    #expect(scene.session.editRecipe.cutouts == [band] && scene.session.editRecipe.crop == expected)
    let output = try #require(canvas.backdropFrame.image)
    #expect(output.width == 15 && output.height == 13)
    var oracle: [UInt8] = []
    for row in 0..<expected.height { for column in 0..<expected.width {
        let shown = expected.y + row
        oracle.append(contentsOf: smallBoxPixel(expected.x + column, shown < 10 ? shown : shown + 5))
    } }
    #expect(smallBoxBytes(output) == oracle)
}
}
