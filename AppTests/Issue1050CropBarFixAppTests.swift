import AppKit
import MadoApplication
import MadoCore
import MadoMacUI
import Testing

/// Holds the canvas's off-main recipe render until `release()`; `entered` turns true once a render waits here.
private actor CropBarRenderGate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false
    private(set) var entered = 0
    func execute(_ work: @escaping @Sendable () throws -> CGImage) async throws -> CGImage {
        entered += 1
        if !open { await withCheckedContinuation { waiting.append($0) } }
        return try work()
    }
    func release() {
        open = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}

@MainActor private func cropBarKey(_ window: NSWindow, _ code: UInt16, _ characters: String,
                                   modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
}

/// The tools are back exactly as with no draft: bar hidden, both tool groups shown, canvas holds focus.
@MainActor private func expectToolsBack(_ controller: CanvasWindowController, _ how: String,
                                        focus: Bool = true) {
    #expect(!controller.session.hasCropDraft, "\(how): draft ended")
    #expect(controller.cropBar.isHidden, "\(how): crop bar hidden")
    #expect(controller.chromeOverlay.groups.allSatisfy { !$0.isHidden }, "\(how): tools shown again")
    if focus { #expect(controller.window?.firstResponder === controller.canvas, "\(how): canvas focused") }
}

@MainActor private func selectMiddle(_ controller: CanvasWindowController) throws {
    let frame = controller.canvas.backdropFrame
    let start = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width / 4, y: frame.sourceSize.height / 4))
    let end = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width * 3 / 4,
                                                  y: frame.sourceSize.height * 3 / 4))
    #expect(try controller.canvas.selectInternalCrop(from: start, to: end))
}

@MainActor @Suite(.serialized) struct Issue1050CropBarFixAppTests {
    // Item 1: the menu offered Crop… while the canvas could not open a box (a recipe still being drawn), so the
    // command did nothing. Crop… is greyed until the frame on screen is the current one; rotate and flip stay
    // available then, because a rotation queues on the recipe and draws when the render returns.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarMenuWaitsForTheCurrentFrame() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let gate = CropBarRenderGate()
        controller.canvas.recipeRenderExecutor = { work in try await gate.execute(work) }
        try context.perform("viewer.rotate-right.menu")
        try await waitUntil("rotation render waiting") { await gate.entered == 1 }
        #expect(try context.enabled("viewer.rotate-left.menu"), "rotate still queues on the recipe")
        #expect(try !context.enabled("viewer.crop.menu"), "Crop… greyed while the rotated frame is drawn")
        try context.perform("viewer.crop.menu")
        #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
        await gate.release()
        try await waitUntil("rotated frame shown") { try context.enabled("viewer.crop.menu") }
        try context.perform("viewer.crop.menu")
        #expect(controller.session.hasCropDraft && !controller.cropBar.isHidden)
        controller.cancelCrop()
    }

    // M1: Undo and Redo of an accepted crop redraw the canvas, with no rotate or flip before; the step goes with
    // the image.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarUndoRedoRedrawWithoutEarlierRotate() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        #expect(controller.canvas.backdropFrame.sourceSize == CGSize(width: 400, height: 600))
        try context.perform("viewer.crop.menu")
        try selectMiddle(controller)
        let selected = try #require(controller.session.pendingCrop)
        (try #require(controller.cropBar.acceptKeyView as? NSButton)).performClick(nil)
        let cropped = CGSize(width: selected.width, height: selected.height)
        try await waitUntil("accepted crop drawn") {
            controller.canvas.backdropFrame.sourceSize == cropped && controller.canvas.currentRecognitionInput != nil
        }
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        controller.undo(undo)
        try await waitUntil("undone crop drawn") {
            controller.canvas.backdropFrame.sourceSize == CGSize(width: 400, height: 600)
                && controller.canvas.currentRecognitionInput != nil
        }
        #expect(controller.session.editRecipe.crop == nil)
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(redo))
        controller.redo(redo)
        try await waitUntil("redone crop drawn") {
            controller.canvas.backdropFrame.sourceSize == cropped && controller.canvas.currentRecognitionInput != nil
        }
        controller.open(context.second)
        try await waitUntil("second image shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL == context.second && controller.session.imageStatus == .showing
                && window.undoManager?.canUndo != true
        }
        #expect(controller.session.editRecipe.crop == nil)
    }

    // Undo and Redo titles name the crop exactly, in the running language.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarUndoTitlesAreExact() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        try context.perform("viewer.crop.menu")
        try selectMiddle(controller)
        (try #require(controller.cropBar.acceptKeyView as? NSButton)).performClick(nil)
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        let zh = Locale.current.language.languageCode?.identifier == "zh"
        #expect(undo.title == (zh ? "撤销裁剪" : "Undo Crop"))
        controller.undo(undo)
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(redo))
        #expect(redo.title == (zh ? "重做裁剪" : "Redo Crop"))
        // A rotation keeps its own titles; the crop mapping does not claim it.
        try context.perform("viewer.rotate-left.menu")
        #expect(controller.validateMenuItem(undo))
        #expect(undo.title != (zh ? "撤销裁剪" : "Undo Crop"))
    }

    // M2: with a draft open, bare Esc, ← and → reach the box even though the View menu carries them; a click on
    // the same menu items keeps today's behaviour.
    @Test(.timeLimit(.minutes(1))) func issue1050CropBarBareMenuKeysBelongToTheBox() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        let main = try #require(NSApp.mainMenu)
        #expect(try context.enabled("command.next.menu"), "the folder has a next image")
        try context.perform("viewer.crop.menu")
        try selectMiddle(controller)
        let start = try #require(controller.session.pendingCrop)
        #expect(main.performKeyEquivalent(with: try cropBarKey(window, 124, "\u{F703}")))
        #expect(controller.session.hasCropDraft && controller.session.imageLoader.fileURL == context.first)
        #expect(controller.session.pendingCrop?.x == start.x + 1)
        #expect(main.performKeyEquivalent(with: try cropBarKey(window, 123, "\u{F702}")))
        #expect(controller.session.hasCropDraft && controller.session.imageLoader.fileURL == context.first)
        #expect(controller.session.pendingCrop?.x == start.x)
        #expect(main.performKeyEquivalent(with: try cropBarKey(window, 53, "\u{1b}")))
        #expect(!controller.session.hasCropDraft && controller.session.mode == .viewing
            && !controller.gridShellVisible && controller.session.imageLoader.fileURL == context.first)
        expectToolsBack(controller, "bare Esc")
        #expect(controller.session.editRecipe.crop == nil)
        // Clicking Next keeps today's behaviour: the image changes and the draft goes.
        try context.perform("viewer.crop.menu")
        try context.perform("command.next.menu")
        try await waitUntil("next image shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL?.resolvingSymlinksInPath() == context.second.resolvingSymlinksInPath()
                && controller.session.imageStatus == .showing
        }
        expectToolsBack(controller, "Next clicked")
    }

    // L3: Return accepts only without ⌘, ⌃ or ⌥, on the canvas and on a focused bar button.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarReturnAcceptsOnlyWithoutModifiers() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        try context.perform("viewer.crop.menu")
        try selectMiddle(controller)
        let accept = try #require(controller.cropBar.acceptKeyView as? NSButton)
        for modifier in [NSEvent.ModifierFlags.command, .control, .option] {
            controller.canvas.keyDown(with: try cropBarKey(window, 36, "\r", modifiers: modifier))
            #expect(controller.session.hasCropDraft, "canvas: Return with \(modifier.rawValue) keeps the draft")
            accept.keyDown(with: try cropBarKey(window, 36, "\r", modifiers: modifier))
            #expect(controller.session.hasCropDraft, "Accept: Return with \(modifier.rawValue) keeps the draft")
        }
        #expect(controller.session.editRecipe.crop == nil)
        accept.keyDown(with: try cropBarKey(window, 36, "\r", modifiers: [.shift]))
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe.crop != nil)
    }

    // Cancel brings back the zoom and position from before, also when the window was resized during the draft:
    // the same as the resize would have given with no draft.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarCancelAfterResizeRestoresZoom() async throws {
        func zoomed(_ context: Issue690Context) async throws -> CanvasWindowController {
            let controller = try await context.open()
            #expect(controller.route(.zoomIn, from: .menu))
            #expect(controller.route(.zoomIn, from: .menu))
            return controller
        }
        let reference = try await Issue690Context()
        let expected: CanvasTransform
        do {
            defer { reference.close() }
            let controller = try await zoomed(reference)
            try #require(controller.window).setContentSize(NSSize(width: 900, height: 620))
            controller.canvas.layoutSubtreeIfNeeded()
            expected = controller.canvas.backdropFrame.transform
        }
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await zoomed(context)
        let before = controller.canvas.backdropFrame.transform
        try context.perform("viewer.crop.menu")
        #expect(controller.canvas.backdropFrame.transform.zoom != before.zoom, "the draft fits the image")
        try #require(controller.window).setContentSize(NSSize(width: 900, height: 620))
        controller.canvas.layoutSubtreeIfNeeded()
        (try #require(controller.cropBar.cancelKeyView as? NSButton)).performClick(nil)
        let restored = controller.canvas.backdropFrame.transform
        #expect(restored.zoom == expected.zoom)
        #expect(restored.origin == expected.origin)
    }

    // Every way a draft ends brings the tools back, also when it opens and ends in one main-actor turn.
    @Test(.timeLimit(.minutes(3))) func issue1050CropBarEveryDraftEndBringsToolsBack() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)

        try context.perform("viewer.crop.menu")
        controller.canvas.keyDown(with: try cropBarKey(window, 53, "\u{1b}"))
        expectToolsBack(controller, "Esc on the canvas")

        try context.perform("viewer.crop.menu")
        let cancel = try #require(controller.cropBar.cancelKeyView as? NSButton)
        #expect(window.makeFirstResponder(cancel))
        cancel.keyDown(with: try cropBarKey(window, 49, " "))
        expectToolsBack(controller, "Space on Cancel")

        try context.perform("viewer.crop.menu")
        let accept = try #require(controller.cropBar.acceptKeyView as? NSButton)
        #expect(window.makeFirstResponder(accept))
        accept.keyDown(with: try cropBarKey(window, 53, "\u{1b}"))
        expectToolsBack(controller, "Esc on Accept")

        // Same turn: open and cancel, open and accept an unchanged box.
        try context.perform("viewer.crop.menu")
        controller.cancelCrop()
        expectToolsBack(controller, "same-turn cancel")
        try context.perform("viewer.crop.menu")
        controller.acceptCrop()
        expectToolsBack(controller, "same-turn accept of the full box")
        try context.perform("viewer.crop.menu")
        try selectMiddle(controller)
        controller.acceptCrop()
        expectToolsBack(controller, "same-turn accept")
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        controller.undo(undo)
        try await waitUntil("crop undone") {
            controller.canvas.backdropFrame.sourceSize == CGSize(width: 400, height: 600)
                && (try? context.enabled("viewer.crop.menu")) == true
        }

        // Same turn: open, then a failed reload.
        try context.perform("viewer.crop.menu")
        controller.canvas.showFailure()
        expectToolsBack(controller, "same-turn failure", focus: false)
        controller.open(context.first)
        try await waitUntil("first image shown again", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && (try? context.enabled("viewer.crop.menu")) == true
        }

        // Opening a folder (the grid) ends the draft and takes the bar away.
        try context.perform("viewer.crop.menu")
        controller.openGrantedFolder(context.folder)
        try await waitUntil("folder grid shown") { controller.gridShellVisible }
        #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden, "folder opened: draft and bar gone")
    }
}
