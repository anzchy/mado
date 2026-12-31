import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

@MainActor private func cropFixKey(_ window: NSWindow, _ character: String, _ code: UInt16,
                                   _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        characters: character, charactersIgnoringModifiers: character,
        isARepeat: false, keyCode: code))
}

@MainActor private func cropFixSelect(_ controller: CanvasWindowController) throws -> CropRect {
    let canvas = controller.canvas
    #expect(try canvas.beginInternalCrop())
    let transform = canvas.backdropFrame.transform
    #expect(try canvas.selectInternalCrop(from: transform.imageToView(CGPoint(x: 40, y: 30)),
                                          to: transform.imageToView(CGPoint(x: 180, y: 240))))
    return try #require(controller.session.pendingCrop)
}

@MainActor @Suite(.serialized) struct Issue1050CropBoxCompletionTests {
    @Test(.timeLimit(.minutes(3))) func issue1050CropFixMenuTurnsAreRefusedDuringDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let box = try cropFixSelect(controller)
        let recipe = controller.session.editRecipe
        for id in ["viewer.rotate-left.menu", "viewer.rotate-right.menu",
                   "viewer.flip-horizontal.menu", "viewer.flip-vertical.menu"] {
            let item = try context.item(id)
            #expect(!context.menu.validateMenuItem(item), "\(id) disabled during crop")
            try context.perform(id)
            #expect(controller.session.editRecipe == recipe && controller.session.pendingCrop == box, "\(id)")
        }
        for (key, code, flags) in [("r", UInt16(15), NSEvent.ModifierFlags.command),
                                   ("r", UInt16(15), [.option, .command]),
                                   ("h", UInt16(4), [.shift, .command]),
                                   ("v", UInt16(9), [.shift, .command])] {
            _ = try #require(NSApp.mainMenu).performKeyEquivalent(with: cropFixKey(window, key, code, flags))
            #expect(controller.session.editRecipe == recipe && controller.session.pendingCrop == box)
        }
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixUndoRedoAndSaveExportCannotAlterDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        try context.perform("viewer.rotate-right.menu")
        await controller.canvas.waitForRecipeRenders()
        let box = try cropFixSelect(controller)
        let recipe = controller.session.editRecipe
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(!controller.validateMenuItem(undo) && !controller.validateMenuItem(redo))
        controller.undo(undo)
        controller.redo(redo)
        #expect(controller.session.editRecipe == recipe && controller.session.pendingCrop == box)
        for (key, flags) in [("z", NSEvent.ModifierFlags.command), ("z", [.shift, .command])] {
            _ = try #require(NSApp.mainMenu).performKeyEquivalent(with: cropFixKey(window, key, 6, flags))
            #expect(controller.session.editRecipe == recipe && controller.session.pendingCrop == box)
        }
        #expect(!context.menu.validateMenuItem(try context.item("annotate.save.menu")))
        #expect(!context.menu.validateMenuItem(try context.item("viewer.export.menu")))
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixNavigationAndCloseDropDraftWithoutPrompt() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let original = controller.session.editRecipe
        _ = try cropFixSelect(controller)
        try #require(controller.route(.next, from: .menu), "Next Image routes from the App menu")
        try await waitUntil("second image shown after crop draft", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.imageStatus == .showing
                && controller.canvas.hasImage
        }
        #expect(controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                == context.second.resolvingSymlinksInPath())
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe == original)
        #expect(context.alerts.isEmpty)
        _ = try cropFixSelect(controller)
        let window = try #require(controller.window)
        #expect(controller.windowShouldClose(window))
        #expect(context.alerts.isEmpty)
        window.close()
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe == original)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixNoDraftDoubleClickAndScrollKeepCanvasRoute() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let canvas = controller.canvas
        let window = try #require(controller.window)
        let before = canvas.backdropFrame.transform
        let recipe = controller.session.editRecipe
        let centre = canvas.backdropFrame.transform.imageToView(CGPoint(x: 200, y: 300))
        let point = canvas.convert(centre, to: nil)
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 2, pressure: 1))
        let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: point,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 2, pressure: 1))
        canvas.mouseDown(with: down)
        canvas.mouseUp(with: up)
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                      wheelCount: 1, wheel1: 12, wheel2: 0, wheel3: 0))
        canvas.scrollWheel(with: try #require(NSEvent(cgEvent: cg)))
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe == recipe)
        #expect(canvas.backdropFrame.transform.origin == before.origin)
        #expect(canvas.backdropFrame.transform.zoom == before.zoom)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixMenuBlocksImageWritingAndRecognitionActions() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let box = try cropFixSelect(controller)
        let recipe = controller.session.editRecipe
        let refused = ["annotate.save.menu", "viewer.export.menu", "annotate.enter.menu",
                       "viewer.recognise-text.menu", "viewer.recognise-table.menu",
                       "folder.sort.name.menu", "folder.loop.menu"]
        for id in refused {
            let item = try context.item(id)
            let enabled = context.menu.validateMenuItem(item)
            #expect(!enabled, "\(id) is refused during a crop draft")
            // A disabled menu item still has an action. Calling it directly must refuse too.
            if !enabled { try context.perform(id) }
            #expect(controller.session.hasCropDraft && controller.session.pendingCrop == box, "\(id)")
            #expect(controller.session.editRecipe == recipe && !controller.session.isAnnotating, "\(id)")
        }
        let more = context.menu.makeViewerMoreMenu(fileName: "a.png")
        for id in ["viewer.more.flip-horizontal", "viewer.more.flip-vertical"] {
            let item = try #require(more.items.first { $0.accessibilityIdentifier() == id })
            #expect(!context.menu.validateMenuItem(item))
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
            #expect(controller.session.pendingCrop == box && controller.session.editRecipe == recipe)
        }
        let copy = NSMenuItem(title: "Copy", action: #selector(CanvasWindowController.copy(_:)),
                              keyEquivalent: "c")
        #expect(!controller.validateMenuItem(copy))
        controller.copy(copy)
        #expect(controller.session.pendingCrop == box && controller.session.editRecipe == recipe)
        #expect(!controller.gridShellVisible, "the Grid-only image context menu is unreachable in the viewer")
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixZoomAndInspectorMenuKeepDraftAligned() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let box = try cropFixSelect(controller)
        let before = try #require(try controller.canvas.internalCropRect())
        try context.perform("command.zoomIn.menu")
        let after = try #require(try controller.canvas.internalCropRect())
        #expect(controller.session.pendingCrop == box && controller.session.hasCropDraft)
        #expect(after.width > before.width && after.height > before.height)
        try context.perform("command.inspector.menu")
        #expect(controller.session.pendingCrop == box && controller.session.hasCropDraft)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixMenuAvailabilityReturnsAfterCancel() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let ids = ["viewer.rotate-left.menu", "viewer.flip-horizontal.menu",
                   "annotate.save.menu", "viewer.export.menu", "viewer.recognise-text.menu"]
        let items = try ids.map { try context.item($0) }
        let before = items.map { context.menu.validateMenuItem($0) }
        _ = try cropFixSelect(controller)
        for item in items { #expect(!context.menu.validateMenuItem(item)) }
        try controller.canvas.cancelInternalCrop()
        #expect(items.map { context.menu.validateMenuItem($0) } == before)
        try context.perform("viewer.rotate-left.menu")
        #expect(controller.session.editRecipe.orientation.quarterTurns == 3)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixPreviousAndReturnMenuRetireDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let recipe = controller.session.editRecipe
        try #require(controller.route(.next, from: .menu))
        try await waitUntil("second image shown", timeout: .seconds(30)) {
            controller.session.imageStatus == .showing && controller.canvas.hasImage
                && controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                    == context.second.resolvingSymlinksInPath()
        }
        _ = try cropFixSelect(controller)
        try context.perform("command.previous.menu")
        try await waitUntil("first image shown after Previous menu", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.imageStatus == .showing
                && controller.session.imageLoader.fileURL?.resolvingSymlinksInPath()
                    == context.first.resolvingSymlinksInPath()
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
        _ = try cropFixSelect(controller)
        controller.session.updateFocus(.canvas)
        try context.perform("command.escape.menu")
        try await waitUntil("viewer returned to folder", timeout: .seconds(30)) {
            !controller.session.hasCropDraft && controller.session.mode == .browsing
        }
        #expect(controller.session.editRecipe == recipe && context.alerts.isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func issue1050CropFixCommandWMenuClosesDraftWithoutPrompt() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let recipe = controller.session.editRecipe
        _ = try cropFixSelect(controller)
        let main = try #require(NSApp.mainMenu)
        let close = try #require(main.items.flatMap { $0.submenu?.items ?? [] }.first {
            $0.action == #selector(NSWindow.performClose(_:)) && $0.keyEquivalent == "w"
        })
        #expect(close.target == nil)
        // The sandboxed App runner has no key window. Supply the real window as the
        // menu item's responder target while preserving its key and action.
        close.target = window
        defer { close.target = nil }
        #expect(try #require(NSApp.mainMenu).performKeyEquivalent(
            with: cropFixKey(window, "w", 13, [.command])))
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe == recipe)
        #expect(context.alerts.isEmpty && !window.isVisible)
    }
}
