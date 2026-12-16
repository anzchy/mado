import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

private let issue1049NativeColors: [[UInt8]] = [
    [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255],
    [255, 255, 0, 255], [0, 255, 255, 255], [255, 0, 255, 255],
]

private func issue1049NativeFixture() throws -> CGImage {
    let bytes = issue1049NativeColors.flatMap { $0 }
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    return try #require(CGImage(width: 3, height: 2, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: 12, space: space,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

private func issue1049NativeRows(_ image: CGImage?) throws -> [String] {
    let image = try #require(image)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return (0..<image.height).map { y in
        String((0..<image.width).map { x -> Character in
            let i = (y * image.width + x) * 4
            let pixel = Array(bytes[i..<i + 4])
            let index = issue1049NativeColors.firstIndex(of: pixel)
            return index.map { Character(UnicodeScalar(65 + $0)!) } ?? "?"
        })
    }
}

@MainActor private func issue1049NativeEdit(_ actionName: String, window: NSWindow) throws {
    let action = NSSelectorFromString(actionName)
    let items = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
    let item = try #require(items.first { $0.action == action })
    #expect(item.target == nil)
    var responder: NSResponder? = window.firstResponder
    while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
    let target = try #require(responder)
    #expect((target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true)
    _ = target.perform(action, with: item)
}

// #1049 · P5-03 · EDIT-01. Native entry points are specified here before their implementation.
// The package suite owns the literal raster oracle; these tests check the App menu, window Undo, and keyboard route.

@MainActor @Suite(.serialized) struct Issue1049ViewerFlipAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipActionsViewAndMoreShareOneUndoRoute() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let horizontal = try context.item("viewer.flip-horizontal.menu")
        let vertical = try context.item("viewer.flip-vertical.menu")
        #expect(context.menu.validateMenuItem(horizontal))
        #expect(context.menu.validateMenuItem(vertical))

        let more = context.menu.makeViewerMoreMenu(fileName: "a.png")
        let moreHorizontal = try #require(more.items.first {
            $0.accessibilityIdentifier() == "viewer.more.flip-horizontal"
        })
        let moreVertical = try #require(more.items.first {
            $0.accessibilityIdentifier() == "viewer.more.flip-vertical"
        })
        #expect(moreHorizontal.action == horizontal.action && moreHorizontal.target === horizontal.target)
        #expect(moreVertical.action == vertical.action && moreVertical.target === vertical.target)
        #expect(context.menu.validateMenuItem(moreHorizontal) && context.menu.validateMenuItem(moreVertical))

        try context.perform("viewer.rotate-right.menu")
        #expect(controller.session.editRecipe.orientation.quarterTurns == 1)
        #expect(NSApp.sendAction(try #require(moreHorizontal.action), to: moreHorizontal.target, from: moreHorizontal))
        #expect(controller.session.editRecipe.orientation.quarterTurns == 3,
                "a horizontal flip after a quarter turn changes the stored turn to mirror the displayed axis")
        #expect(controller.session.editRecipe.orientation.isMirrored)
        #expect(NSApp.sendAction(try #require(vertical.action), to: vertical.target, from: vertical))
        #expect(controller.session.editRecipe.orientation.quarterTurns == 3)
        #expect(!controller.session.editRecipe.orientation.isMirrored)

        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        controller.undo(undo)
        #expect(controller.session.editRecipe.orientation.isMirrored)
        controller.undo(undo)
        #expect(controller.session.editRecipe.orientation.quarterTurns == 1)
        #expect(!controller.session.editRecipe.orientation.isMirrored)
        #expect(controller.validateMenuItem(redo))
        controller.redo(redo)
        #expect(controller.session.editRecipe.orientation.isMirrored)
    }

    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipKeysUseNativeMenuAndApprovedLabels() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let horizontal = try context.item("viewer.flip-horizontal.menu")
        let vertical = try context.item("viewer.flip-vertical.menu")
        #expect(horizontal.title == String(localized: "Flip Horizontal"))
        #expect(vertical.title == String(localized: "Flip Vertical"))
        #expect(horizontal.keyEquivalent == "h" && horizontal.keyEquivalentModifierMask == [.shift, .command])
        #expect(vertical.keyEquivalent == "v" && vertical.keyEquivalentModifierMask == [.shift, .command])

        let catalog = ShortcutCatalog(menu: try #require(NSApp.mainMenu), language: .simplifiedChinese)
        let viewer = try #require(catalog.cards.first { $0.id == .viewer })
        #expect(viewer.rows.contains { $0.name == "水平翻转" && $0.keycaps == ["⇧", "⌘", "H"] })
        #expect(viewer.rows.contains { $0.name == "垂直翻转" && $0.keycaps == ["⇧", "⌘", "V"] })

        let window = try #require(controller.window)
        _ = window.makeFirstResponder(controller.canvas)
        let h = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "H",
            charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
        #expect(try #require(NSApp.mainMenu).performKeyEquivalent(with: h))
        #expect(controller.session.editRecipe.orientation.isMirrored)
        let v = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "V",
            charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9))
        #expect(try #require(NSApp.mainMenu).performKeyEquivalent(with: v))
        #expect(!controller.session.editRecipe.orientation.isMirrored)
    }

    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipGuardsRejectUnavailableViewerContexts() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let horizontal = try context.item("viewer.flip-horizontal.menu")
        let vertical = try context.item("viewer.flip-vertical.menu")
        let more = context.menu.makeViewerMoreMenu(fileName: "a.png")
        let moreHorizontal = try #require(more.items.first {
            $0.accessibilityIdentifier() == "viewer.more.flip-horizontal"
        })
        #expect(context.menu.validateMenuItem(horizontal) && context.menu.validateMenuItem(moreHorizontal))

        controller.enterAnnotateMode()
        #expect(controller.session.isAnnotating)
        #expect(!context.menu.validateMenuItem(horizontal) && !context.menu.validateMenuItem(vertical))
        #expect(!context.menu.validateMenuItem(moreHorizontal))
        let before = controller.session.editRecipe
        #expect(NSApp.sendAction(try #require(horizontal.action), to: horizontal.target, from: horizontal))
        #expect(controller.session.editRecipe == before, "a stale action cannot flip Annotate Mode")

        context.ui.answer = .discard
        try context.key("\u{1b}", code: 53)
        try await waitUntil("left Annotate Mode") { !controller.session.isAnnotating }
        controller.showGrid()
        #expect(!context.menu.validateMenuItem(horizontal) && !context.menu.validateMenuItem(vertical))
        #expect(!context.menu.validateMenuItem(moreHorizontal))
        #expect(NSApp.sendAction(try #require(vertical.action), to: vertical.target, from: vertical))
        #expect(controller.session.editRecipe.isIdentity)
    }

    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipPreviewPixelsAndEditMenuHistory() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        _ = window.makeFirstResponder(controller.canvas)
        try await waitUntil("image refinement settled") { controller.session.imageLoader.phase == .settled }
        controller.canvas.install(DecodedImage(image: try issue1049NativeFixture(),
            sourcePixelSize: CGSize(width: 3, height: 2), formatIdentifier: "public.png"))
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["ABC", "DEF"])

        try context.perform("viewer.rotate-right.menu")
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["DA", "EB", "FC"])
        try context.perform("viewer.flip-horizontal.menu")
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["AD", "BE", "CF"])
        try issue1049NativeEdit("undo:", window: window)
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["DA", "EB", "FC"])
        try issue1049NativeEdit("undo:", window: window)
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["ABC", "DEF"])
        try issue1049NativeEdit("redo:", window: window)
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["DA", "EB", "FC"])
        try issue1049NativeEdit("undo:", window: window)
        await controller.canvas.waitForRecipeRenders()
        try context.perform("viewer.flip-horizontal.menu")
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["CBA", "FED"])
        try context.perform("viewer.rotate-right.menu")
        await controller.canvas.waitForRecipeRenders()
        #expect(try issue1049NativeRows(controller.canvas.backdropFrame.image) == ["FC", "EB", "DA"])
    }

    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipUnavailableFormatsSheetAndEmptyCanvas() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let horizontal = try context.item("viewer.flip-horizontal.menu")
        let vertical = try context.item("viewer.flip-vertical.menu")
        let window = try #require(controller.window)
        #expect(context.menu.validateMenuItem(horizontal) && context.menu.validateMenuItem(vertical))

        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: .titled, backing: .buffered, defer: false)
        window.beginSheet(sheet, completionHandler: nil)
        #expect(window.attachedSheet === sheet)
        #expect(!context.menu.validateMenuItem(horizontal) && !context.menu.validateMenuItem(vertical))
        window.endSheet(sheet)

        try await waitUntil("image refinement settled") { controller.session.imageLoader.phase == .settled }
        let image = try issue1049NativeFixture()
        for format in ["com.compuserve.gif", "com.adobe.pdf", "public.camera-raw-image", nil] as [String?] {
            controller.canvas.install(DecodedImage(image: image, sourcePixelSize: CGSize(width: 3, height: 2),
                formatIdentifier: format))
            #expect(!context.menu.validateMenuItem(horizontal) && !context.menu.validateMenuItem(vertical),
                    "unsupported format \(format ?? "unknown")")
            let before = controller.session.editRecipe
            #expect(NSApp.sendAction(try #require(horizontal.action), to: horizontal.target, from: horizontal))
            #expect(controller.session.editRecipe == before)
        }
        controller.canvas.showFailure()
        #expect(!context.menu.validateMenuItem(horizontal) && !context.menu.validateMenuItem(vertical))
    }

    @Test(.timeLimit(.minutes(3))) func issue1049NativeFlipFirstEditDropsUndoWhenImageChanges() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        try context.perform("viewer.flip-horizontal.menu")
        #expect(controller.session.editRecipe.orientation.isMirrored)
        #expect(controller.validateMenuItem(undo))
        // #1065: leaving the unsaved flip asks first; 不保存 moves on.
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await waitUntil("replacement image and identity recipe", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
                && controller.session.editRecipe.isIdentity && !controller.validateMenuItem(undo)
        }
        controller.undo(undo)
        #expect(controller.session.editRecipe.isIdentity)
    }
}
