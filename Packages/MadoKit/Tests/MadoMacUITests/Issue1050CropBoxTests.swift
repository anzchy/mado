import AppKit
import Testing
import MadoCore
@testable import MadoApplication
@testable import MadoMacUI

@MainActor private func cropBoxScene() async -> StatesScene {
    let scene = StatesScene(width: 400)
    let pipeline = StatesPipeline(), leases = StatesLeases()
    await scene.open(URL(fileURLWithPath: "/photos/A.png"), pipeline: pipeline, leases: leases)?.value
    let bytes = Data(repeating: 255, count: 40 * 30 * 4)
    let image = CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                      formatIdentifier: "public.png"))
    return scene
}

@MainActor private func boxMouse(_ canvas: CanvasView, _ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
}

@MainActor private func boxKey(_ code: UInt16, _ characters: String, shift: Bool = false) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
        modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: 0,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: false, keyCode: code))
}

@MainActor private func boxRaster(_ canvas: CanvasView, scale: Int) throws -> NSBitmapImageRep {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil,
        pixelsWide: Int(canvas.bounds.width) * scale, pixelsHigh: Int(canvas.bounds.height) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = canvas.bounds.size
    canvas.cacheDisplay(in: canvas.bounds, to: rep)
    return rep
}

private func boxRGB(_ bitmap: NSBitmapImageRep, point: CGPoint, scale: Int) -> [Int] {
    guard let color = bitmap.colorAt(x: Int(point.x * CGFloat(scale)),
                                    y: Int(point.y * CGFloat(scale)))?.usingColorSpace(.deviceRGB) else { return [] }
    return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
}

private func boxImageBytes(_ image: CGImage) -> [UInt8] {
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

@Suite(.serialized) struct Issue1050CropBoxTests {

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropInputStartOwnsKeyboardFocusAfterTool() async throws {
    let scene = await cropBoxScene()
    defer { scene.window.close() }
    let zoom = try #require(scene.chrome.tools.first { $0.command == .zoomIn })
    #expect(scene.window.makeFirstResponder(zoom))
    #expect(scene.window.firstResponder === zoom)
    #expect(try scene.canvas.beginInternalCrop())
    #expect(scene.window.firstResponder === scene.canvas,
            "an open crop box owns Return, Esc and arrow keys even when a tool was focused")
    scene.canvas.keyDown(with: try boxKey(48, "\t"))
    #expect(scene.window.firstResponder === scene.canvas && scene.session.hasCropDraft)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050CropInputCanvasGesturesKeepSourceSelection() async throws {
    let scene = await cropBoxScene()
    defer { scene.window.close() }
    let canvas = scene.canvas
    var textPresses = 0
    canvas.onTextPress = { _ in textPresses += 1; return true }
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 8, y: 6)),
                                         to: t.imageToView(CGPoint(x: 30, y: 24))))
    let selected = try #require(scene.session.pendingCrop)
    let before = try #require(try canvas.internalCropRect())
    canvas.magnify(by: log(2), at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    let after = try #require(try canvas.internalCropRect())
    #expect(after.width > before.width && after.height > before.height)
    let point = canvas.convert(CGPoint(x: after.midX, y: after.midY), to: nil)
    let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
        modifierFlags: [], timestamp: 0, windowNumber: scene.window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
    let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
        modifierFlags: [], timestamp: 0, windowNumber: scene.window.windowNumber,
        context: nil, eventNumber: 1, clickCount: 2, pressure: 1))
    canvas.mouseDown(with: down)
    canvas.mouseUp(with: up)
    let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                     wheelCount: 1, wheel1: 12, wheel2: 0, wheel3: 0))
    canvas.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
    #expect(scene.session.hasCropDraft && scene.session.pendingCrop == selected)
    #expect(scene.session.editRecipe == .identity && textPresses == 0)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxOpensFullAndAcceptsWithoutUndo() async throws {
    let scene = await cropBoxScene()
    #expect(try scene.canvas.beginInternalCrop())
    let frame = try #require(try scene.canvas.internalCropRect())
    let transform = scene.canvas.backdropFrame.transform
    #expect(frame.minX == transform.imageToView(.zero).x)
    #expect(frame.maxX == transform.imageToView(CGPoint(x: 40, y: 30)).x)
    #expect(scene.canvas.internalCropPixelSize == CGSize(width: 40, height: 30))
    #expect(scene.canvas.internalCropCanAccept)
    #expect(try scene.canvas.confirmInternalCrop(undoManager: scene.window.undoManager) == false)
    #expect(!scene.session.hasCropDraft && !scene.window.undoManager!.canUndo)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxMouseMovesAndResizesInSourcePixels() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    #expect(try canvas.beginInternalCrop())
    canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 10, y: 8)),
                                          to: t.imageToView(CGPoint(x: 30, y: 23))))
    let inside = t.imageToView(CGPoint(x: 20, y: 16))
    canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, inside))
    canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged,
                                           t.imageToView(CGPoint(x: 25, y: 18))))
    canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, inside))
    #expect(scene.session.pendingCrop == CropRect(fromX: 15, fromY: 10, toX: 35, toY: 25,
                                                  imageWidth: 40, imageHeight: 30))
    let corner = t.imageToView(CGPoint(x: 15, y: 10))
    canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, corner))
    canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged,
                                           t.imageToView(CGPoint(x: 39, y: 29))))
    canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, corner))
    #expect(scene.session.pendingCrop?.width == 1 && scene.session.pendingCrop?.height == 1)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxKeysMoveAndBlockViewerCommands() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 10, y: 8)),
                                          to: t.imageToView(CGPoint(x: 20, y: 18))))
    var commands = 0
    canvas.onCommand = { _ in commands += 1; return true }
    canvas.keyDown(with: try boxKey(124, "\u{F703}"))
    canvas.keyDown(with: try boxKey(125, "\u{F701}", shift: true))
    #expect(scene.session.pendingCrop?.x == 11 && scene.session.pendingCrop?.y == 18)
    canvas.keyDown(with: try boxKey(49, " "))
    #expect(commands == 0 && scene.session.hasCropDraft)
    canvas.keyDown(with: try boxKey(53, "\u{1b}"))
    #expect(!scene.session.hasCropDraft && scene.session.editRecipe == .identity)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxEveryHandleAndOutsideDrawUseCanvasMouseEvents() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    #expect(try canvas.beginInternalCrop())
    canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
    let t = canvas.backdropFrame.transform
    let start = t.imageToView(CGPoint(x: 10, y: 8))
    let end = t.imageToView(CGPoint(x: 30, y: 23))
    let offset = CGPoint(x: t.imageToView(CGPoint(x: 3, y: 2)).x - t.imageToView(.zero).x,
                         y: t.imageToView(CGPoint(x: 3, y: 2)).y - t.imageToView(.zero).y)
    let cases: [(ViewerCropOverlay.Drag, (Int, Int, Int, Int))] = [
        (.northWest, (13, 10, 30, 23)), (.north, (10, 10, 30, 23)),
        (.northEast, (10, 10, 33, 23)), (.east, (10, 8, 33, 23)),
        (.southEast, (10, 8, 33, 25)), (.south, (10, 8, 30, 25)),
        (.southWest, (13, 8, 30, 25)), (.west, (13, 8, 30, 23)),
    ]
    for (handle, expected) in cases {
        #expect(try canvas.selectInternalCrop(from: start, to: end))
        let rect = try #require(try canvas.internalCropRect())
        let point = ViewerCropOverlay.handlePoint(handle, rect: rect)
        canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, point))
        canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged,
            CGPoint(x: point.x + offset.x, y: point.y + offset.y)))
        canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, point))
        #expect(scene.session.pendingCrop == CropRect(fromX: expected.0, fromY: expected.1,
            toX: expected.2, toY: expected.3, imageWidth: 40, imageHeight: 30), "\(handle)")
    }
    #expect(try canvas.selectInternalCrop(from: start, to: end))
    let outside = t.imageToView(CGPoint(x: 3, y: 3))
    canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, outside))
    canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged,
        t.imageToView(CGPoint(x: 6, y: 6))))
    canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, outside))
    #expect(scene.session.pendingCrop == CropRect(fromX: 3, fromY: 3, toX: 6, toY: 6,
                                                  imageWidth: 40, imageHeight: 30))
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxMoveKeepsSizeAtEveryEdgeOutsideWindow() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    #expect(try canvas.beginInternalCrop())
    canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
    let t = canvas.backdropFrame.transform
    let start = t.imageToView(CGPoint(x: 10, y: 8))
    let end = t.imageToView(CGPoint(x: 30, y: 23))
    let inside = t.imageToView(CGPoint(x: 20, y: 16))
    for (point, expected) in [
        (CGPoint(x: -1000, y: 16), (0, 8)),
        (CGPoint(x: 1000, y: 16), (20, 8)),
        (CGPoint(x: 20, y: -1000), (10, 0)),
        (CGPoint(x: 20, y: 1000), (10, 15)),
    ] {
        #expect(try canvas.selectInternalCrop(from: start, to: end))
        canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, inside))
        canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged, t.imageToView(point)))
        canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, inside))
        #expect(scene.session.pendingCrop?.x == expected.0 && scene.session.pendingCrop?.y == expected.1)
        #expect(scene.session.pendingCrop?.width == 20 && scene.session.pendingCrop?.height == 15)
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxDesignGeometryAndImageOnlyDimInBothAppearancesAndScales() async throws {
    #expect(ViewerCropOverlay.dimAlpha == 0.5)
    #expect(ViewerCropOverlay.outsideLineAlpha == 0.55)
    #expect(ViewerCropOverlay.thirdsAlpha == 0.45)
    #expect(ViewerCropOverlay.lineWidth == 1)
    #expect(ViewerCropOverlay.handleSize == 10)
    #expect(ViewerCropOverlay.handleHitSize == 20)
    for name in [NSAppearance.Name.aqua, .darkAqua] {
        for scale in [1, 2] {
            let scene = await cropBoxScene()
            let canvas = scene.canvas
            canvas.appearance = NSAppearance(named: name)
            canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
            let t = canvas.backdropFrame.transform
            let baseline = try boxRaster(canvas, scale: scale)
            #expect(try canvas.beginInternalCrop())
            #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 10, y: 8)),
                                                  to: t.imageToView(CGPoint(x: 30, y: 23))))
            let selected = try boxRaster(canvas, scale: scale)
            let outside = t.imageToView(CGPoint(x: 5, y: 5))
            let inside = t.imageToView(CGPoint(x: 20, y: 16))
            let canvasPoint = CGPoint(x: 4, y: 4)
            let beforeOutside = boxRGB(baseline, point: outside, scale: scale)
            let afterOutside = boxRGB(selected, point: outside, scale: scale)
            #expect(beforeOutside.count == 3 && afterOutside.count == 3)
            #expect(zip(beforeOutside, afterOutside).allSatisfy { $0.0 - $0.1 >= 110 && $0.0 - $0.1 <= 145 })
            #expect(boxRGB(baseline, point: inside, scale: scale) == boxRGB(selected, point: inside, scale: scale))
            #expect(boxRGB(baseline, point: canvasPoint, scale: scale) == boxRGB(selected, point: canvasPoint, scale: scale))
            let rect = try #require(try canvas.internalCropRect())
            let handle = CGPoint(x: rect.minX - 3, y: rect.minY - 3)
            let beyond = CGPoint(x: rect.minX - 7, y: rect.minY - 7)
            #expect(boxRGB(selected, point: handle, scale: scale).allSatisfy { $0 >= 230 })
            #expect(boxRGB(selected, point: beyond, scale: scale).allSatisfy { $0 <= 145 })
        }
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxExistingCropAndCutoutStartOnWholeVisibleOutput() async throws {
    let existing = await cropBoxScene()
    let old = CropRect(fromX: 5, fromY: 4, toX: 35, toY: 25,
                       imageWidth: 40, imageHeight: 30)
    existing.session.editRecipeState = EditRecipeState(generation: existing.session.imageLoader.generation,
                                                       recipe: EditRecipe(crop: old))
    existing.canvas.refreshEditRecipe()
    await existing.canvas.waitForRecipeRenders()
    #expect(try existing.canvas.beginInternalCrop())
    #expect(existing.canvas.internalCropPixelSize == CGSize(width: 30, height: 21))
    #expect(try existing.canvas.internalCropRect() == ViewerCropOverlay.imageRect(frame: existing.canvas.backdropFrame))
    #expect(try existing.canvas.confirmInternalCrop(undoManager: existing.window.undoManager) == false)
    #expect(existing.session.editRecipe.crop == old && !existing.session.hasCropDraft)

    let cutout = await cropBoxScene()
    let band = try cutout.session.addCutout(top: 10, bottom: 15, sourceWidth: 40, sourceHeight: 30,
                                            undoManager: nil, actionName: nil)
    cutout.canvas.refreshEditRecipe()
    await cutout.canvas.waitForRecipeRenders()
    #expect(try cutout.canvas.beginInternalCrop())
    #expect(cutout.canvas.internalCropPixelSize == CGSize(width: 40, height: 25))
    #expect(try cutout.canvas.internalCropRect() == ViewerCropOverlay.imageRect(frame: cutout.canvas.backdropFrame))
    let t = cutout.canvas.backdropFrame.transform
    #expect(try cutout.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 5, y: 5)),
                                                to: t.imageToView(CGPoint(x: 20, y: 18))))
    #expect(try cutout.canvas.confirmInternalCrop(undoManager: cutout.window.undoManager))
    await cutout.canvas.waitForRecipeRenders()
    #expect(cutout.session.editRecipe.cutouts == [band])
    #expect(cutout.canvas.backdropFrame.image?.width == 15)
    #expect(cutout.canvas.backdropFrame.image?.height == 13)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxAcceptIsOneUndoStepAndCancelChangesNothing() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    let undo = try #require(scene.window.undoManager)
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 5, y: 4)),
                                          to: t.imageToView(CGPoint(x: 25, y: 20))))
    let selected = try #require(scene.session.pendingCrop)
    #expect(try canvas.confirmInternalCrop(undoManager: undo))
    #expect(scene.session.editRecipe.crop == selected && undo.canUndo)
    undo.undo()
    await canvas.waitForRecipeRenders()
    #expect(scene.session.editRecipe.crop == nil && undo.canRedo)
    undo.redo()
    await canvas.waitForRecipeRenders()
    #expect(scene.session.editRecipe.crop == selected)
    #expect(try canvas.beginInternalCrop())
    #expect(try canvas.selectInternalCrop(from: canvas.backdropFrame.transform.imageToView(CGPoint(x: 2, y: 2)),
                                          to: canvas.backdropFrame.transform.imageToView(CGPoint(x: 12, y: 12))))
    try canvas.cancelInternalCrop()
    #expect(scene.session.editRecipe.crop == selected && !scene.session.hasCropDraft)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxAbsentLeavesCanvasMouseAndKeysOnExistingRoute() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    var commands = 0
    canvas.onCommand = { _ in commands += 1; return true }
    let centre = canvas.backdropFrame.transform.imageToView(CGPoint(x: 20, y: 15))
    canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, centre))
    canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged,
                                          CGPoint(x: centre.x + 20, y: centre.y)))
    canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, centre))
    canvas.keyDown(with: try boxKey(124, "\u{F703}"))
    #expect(commands == 1)
    #expect(!scene.session.hasCropDraft && scene.session.pendingCrop == nil)
}

@Test(.timeLimit(.minutes(3))) @MainActor
func issue1050BoxMouseAcceptedPixelsMatchScreenBoxInEightOrientations() async throws {
    let width = 40, height = 30
    var source: [UInt8] = []
    for y in 0..<height { for x in 0..<width {
        source.append(contentsOf: [UInt8(10 + x * 5), UInt8(20 + y * 6), UInt8(x + y), 255])
    } }
    let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: Data(source) as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    for orientation in Orientation.allCases {
        let scene = await cropBoxScene()
        scene.state.isHidden = true
        scene.chrome.isHidden = true
        scene.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: width, height: height),
                                          formatIdentifier: "public.png"))
        scene.session.editRecipeState = EditRecipeState(generation: scene.session.imageLoader.generation,
                                                        recipe: EditRecipe(orientation: orientation))
        scene.canvas.refreshEditRecipe()
        await scene.canvas.waitForRecipeRenders()
        #expect(try scene.canvas.beginInternalCrop())
        scene.canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
        let t = scene.canvas.backdropFrame.transform
        let size = orientation.orientedSize(width: width, height: height)
        let x = 8, y = 8, w = size.width - 16, h = size.height - 16
        #expect(try scene.canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: x, y: y)),
                                                    to: t.imageToView(CGPoint(x: x + w, y: y + h))))
        let centre = t.imageToView(CGPoint(x: x + w / 2, y: y + h / 2))
        scene.canvas.mouseDown(with: try boxMouse(scene.canvas, .leftMouseDown, centre))
        let delta = t.imageToView(CGPoint(x: 1, y: 1))
        let zero = t.imageToView(.zero)
        scene.canvas.mouseDragged(with: try boxMouse(scene.canvas, .leftMouseDragged,
            CGPoint(x: centre.x + delta.x - zero.x, y: centre.y + delta.y - zero.y)))
        scene.canvas.mouseUp(with: try boxMouse(scene.canvas, .leftMouseUp, centre))
        let expected = CropRect(fromX: x + 1, fromY: y + 1, toX: x + w + 1, toY: y + h + 1,
                                imageWidth: size.width, imageHeight: size.height)
        #expect(scene.session.pendingCrop == expected)
        let projected = try #require(try scene.canvas.internalCropRect())
        #expect(abs(projected.minX - t.imageToView(CGPoint(x: expected.x, y: expected.y)).x) < 0.5)
        #expect(abs(projected.maxY - t.imageToView(CGPoint(x: expected.x + expected.width,
                                                           y: expected.y + expected.height)).y) < 0.5)
        #expect(try scene.canvas.confirmInternalCrop(undoManager: scene.window.undoManager))
        await scene.canvas.waitForRecipeRenders()
        let output = try #require(scene.canvas.backdropFrame.image)
        #expect(output.width == expected.width && output.height == expected.height)
        let actual = boxImageBytes(output)
        var oracle: [UInt8] = []
        for row in 0..<expected.height { for column in 0..<expected.width {
            let dx = expected.x + column, dy = expected.y + row
            let unturned: (Int, Int) = switch orientation.quarterTurns {
            case 0: (dx, dy)
            case 1: (dy, height - 1 - dx)
            case 2: (width - 1 - dx, height - 1 - dy)
            default: (width - 1 - dy, dx)
            }
            let sx = orientation.isMirrored ? width - 1 - unturned.0 : unturned.0
            let sy = unturned.1
            oracle.append(contentsOf: [UInt8(10 + sx * 5), UInt8(20 + sy * 6), UInt8(sx + sy), 255])
        } }
        #expect(actual == oracle, "orientation \(orientation)")
    }
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxFullSelectionReturnAndAccessibilityValue() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    #expect(try canvas.beginInternalCrop())
    #expect(canvas.accessibilityValue() as? String == "40 × 30")
    #expect(canvas.accessibilityChildren()?.isEmpty != false)
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(.zero),
                                          to: t.imageToView(CGPoint(x: 40, y: 30))))
    #expect(try canvas.confirmInternalCrop(undoManager: scene.window.undoManager) == false)
    #expect(!scene.session.hasCropDraft && !scene.window.undoManager!.canUndo)
    #expect(try canvas.beginInternalCrop())
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 5, y: 5)),
                                          to: t.imageToView(CGPoint(x: 25, y: 20))))
    canvas.keyDown(with: try boxKey(36, "\r"))
    #expect(!scene.session.hasCropDraft)
    #expect(scene.session.editRecipe.crop?.width == 20)
    #expect(canvas.accessibilityValue() as? String == nil)
}

@Test(.timeLimit(.minutes(2))) @MainActor
func issue1050BoxThirdsAppearOnlyWhileMouseDragIsHeld() async throws {
    let scene = await cropBoxScene()
    let canvas = scene.canvas
    scene.state.isHidden = true
    scene.chrome.isHidden = true
    let dark = Data(Array(repeating: [UInt8(70), 70, 70, 255], count: 40 * 30).flatMap { $0 })
    let image = CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 40 * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: CGDataProvider(data: dark as CFData)!, decode: nil,
        shouldInterpolate: false, intent: .defaultIntent)!
    canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 40, height: 30),
                                formatIdentifier: "public.png"))
    canvas.magnify(by: log(4), at: CGPoint(x: 200, y: 150))
    #expect(try canvas.beginInternalCrop())
    let t = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: t.imageToView(CGPoint(x: 10, y: 8)),
                                          to: t.imageToView(CGPoint(x: 30, y: 23))))
    let centre = t.imageToView(CGPoint(x: 20, y: 16))
    canvas.mouseDown(with: try boxMouse(canvas, .leftMouseDown, centre))
    canvas.mouseDragged(with: try boxMouse(canvas, .leftMouseDragged, centre))
    let during = try boxRaster(canvas, scale: 1)
    let rect = try #require(try canvas.internalCropRect())
    let gridPoint = CGPoint(x: rect.minX + rect.width / 3, y: rect.midY)
    canvas.mouseUp(with: try boxMouse(canvas, .leftMouseUp, centre))
    let after = try boxRaster(canvas, scale: 1)
    let grid = boxRGB(during, point: gridPoint, scale: 1)
    let plain = boxRGB(after, point: gridPoint, scale: 1)
    #expect(grid.count == 3 && plain.count == 3)
    #expect(zip(grid, plain).allSatisfy { $0.0 >= $0.1 + 40 })
    canvas.cursorUpdate(with: try boxMouse(canvas, .mouseMoved, centre))
}
}
