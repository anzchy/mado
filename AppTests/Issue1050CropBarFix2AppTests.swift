import AppKit
import MadoApplication
import MadoCore
import MadoMacUI
import Testing

// #1050 slice 2, audit round 1 (gpt F1, opus L5, M1, M2, M5): Cancel changes nothing, plain Undo/Redo titles
// outside the viewer, Esc with the Inspector open, and the draft's lifecycle on close and on opening the grid.

@MainActor private func fix2Key(_ window: NSWindow, _ code: UInt16, _ characters: String,
                                modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: characters,
        charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
}

@MainActor private func fix2Mouse(_ canvas: CanvasView, _ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
    let window = try #require(canvas.window)
    return try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
}

/// What the viewer shows and says about its zoom: the transform, the Session's zoom mode and the scale indicator.
private struct Fix2View: Equatable, CustomStringConvertible {
    let zoom: Double, origin: CGPoint, mode: ViewerZoomMode, label: String?
    var description: String { "zoom \(zoom) origin \(origin) mode \(mode) label \(label ?? "nil")" }
}

@MainActor private func fix2View(_ controller: CanvasWindowController) -> Fix2View {
    let transform = controller.canvas.backdropFrame.transform
    let indicator = controller.chromeOverlay.tools.first { $0.kind == .command(.actualPixels) }
    return Fix2View(zoom: transform.zoom, origin: transform.origin, mode: controller.session.zoomMode,
                    label: indicator?.accessibilityValue() as? String)
}

private enum Fix2Start: CaseIterable { case fit, actualPixels, custom }
private enum Fix2Move: CaseIterable { case pinch, zoomIn, zoomOut, actualPixels, fit, drag, scroll }

/// Fit first, so every start is reached the same way; the custom zoom is an off-centre pinch.
@MainActor private func fix2Start(_ start: Fix2Start, _ controller: CanvasWindowController) {
    #expect(controller.route(.fit, from: .menu))
    switch start {
    case .fit: break
    case .actualPixels: #expect(controller.route(.actualPixels, from: .menu))
    case .custom: controller.canvas.magnify(by: 0.35, at: CGPoint(x: 260, y: 180))
    }
}

@MainActor private func fix2Move(_ move: Fix2Move, _ controller: CanvasWindowController) throws {
    let canvas = controller.canvas
    switch move {
    case .pinch: canvas.magnify(by: 0.4, at: CGPoint(x: 300, y: 200))
    case .zoomIn: _ = controller.route(.zoomIn, from: .menu)
    case .zoomOut: _ = controller.route(.zoomOut, from: .menu)
    case .actualPixels: _ = controller.route(.actualPixels, from: .menu)
    case .fit: _ = controller.route(.fit, from: .menu)
    case .drag:
        let centre = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        let moved = CGPoint(x: centre.x + 60, y: centre.y + 40)
        canvas.mouseDown(with: try fix2Mouse(canvas, .leftMouseDown, centre))
        canvas.mouseDragged(with: try fix2Mouse(canvas, .leftMouseDragged, moved))
        canvas.mouseUp(with: try fix2Mouse(canvas, .leftMouseUp, moved))
    case .scroll:
        let cg = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
                                      wheelCount: 2, wheel1: 24, wheel2: 18, wheel3: 0))
        canvas.scrollWheel(with: try #require(NSEvent(cgEvent: cg)))
    }
}

@MainActor private func fix2Cancel(_ controller: CanvasWindowController) throws {
    (try #require(controller.cropBar.cancelKeyView as? NSButton)).performClick(nil)
    #expect(!controller.session.hasCropDraft)
}

@MainActor private func fix2Resize(_ controller: CanvasWindowController, _ size: NSSize) throws {
    try #require(controller.window).setContentSize(size)
    controller.canvas.layoutSubtreeIfNeeded()
}

@MainActor private func fix2SelectMiddle(_ controller: CanvasWindowController) throws {
    let frame = controller.canvas.backdropFrame
    let start = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width / 4, y: frame.sourceSize.height / 4))
    let end = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width * 3 / 4,
                                                  y: frame.sourceSize.height * 3 / 4))
    #expect(try controller.canvas.selectInternalCrop(from: start, to: end))
}

@MainActor private func fix2ToolsBack(_ controller: CanvasWindowController, _ how: String) {
    #expect(!controller.session.hasCropDraft, "\(how): draft ended")
    #expect(controller.cropBar.isHidden, "\(how): crop bar hidden")
    #expect(controller.chromeOverlay.groups.allSatisfy { !$0.isHidden }, "\(how): tools shown again")
    #expect(controller.window?.firstResponder === controller.canvas, "\(how): canvas focused")
}

/// The key views reached from the canvas, in order, until the loop closes.
@MainActor private func fix2KeyLoop(_ canvas: NSView) -> [ObjectIdentifier] {
    var loop: [ObjectIdentifier] = [], view = canvas.nextKeyView
    while let current = view, current !== canvas, loop.count < 40 {
        loop.append(ObjectIdentifier(current)); view = current.nextKeyView
    }
    return loop
}

/// Lets every main-actor task queued so far run, with no clock.
@MainActor private func fix2Drain() async throws {
    var drained = false
    DispatchQueue.main.async { drained = true }
    for _ in 0..<8 { await Task.yield() }
    try await waitUntil("main queue drained") { drained }
    for _ in 0..<8 { await Task.yield() }
}

private actor Fix2Calls {
    private(set) var count = 0
    func record() { count += 1 }
}

@MainActor @Suite(.serialized) struct Issue1050CropBarFix2AppTests {
    // gpt F1, opus L5: whatever zoom or pan happened during the draft, Cancel brings back both the transform and the
    // zoom mode from before it, and the scale indicator says the same.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2CancelRestoresTransformAndZoomMode() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        for start in Fix2Start.allCases {
            for move in Fix2Move.allCases {
                fix2Start(start, controller)
                let before = fix2View(controller)
                try context.perform("viewer.crop.menu")
                #expect(controller.session.hasCropDraft, "\(start) \(move): draft opened")
                try fix2Move(move, controller)
                try fix2Cancel(controller)
                #expect(fix2View(controller) == before, "\(start) then \(move) then Cancel")
            }
        }
    }

    // A resize during the draft refits the draft's view and its zoom mode becomes Fit; Cancel then gives what the
    // same resize gives with no draft, for the zoom mode from before the draft.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2CancelAfterResizeMatchesTheSameResize() async throws {
        let reference = try await Issue690Context()
        defer { reference.close() }
        let plain = try await reference.open()
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let wide = NSSize(width: 1280, height: 800), narrow = NSSize(width: 900, height: 620)
        for start in Fix2Start.allCases {
            for move in [Fix2Move.pinch, .zoomIn, .actualPixels, .fit] {
                fix2Start(start, plain)
                try fix2Resize(plain, narrow)
                let expected = fix2View(plain)
                try fix2Resize(plain, wide)

                fix2Start(start, controller)
                controller.beginCrop()
                #expect(controller.session.hasCropDraft, "\(start) \(move): draft opened")
                try fix2Move(move, controller)
                try fix2Resize(controller, narrow)
                #expect(controller.session.zoomMode == .fit, "\(start) \(move): the resized draft is fitted")
                try fix2Cancel(controller)
                #expect(fix2View(controller) == expected, "\(start) then \(move), resize, Cancel")
                try fix2Resize(controller, wide)
            }
        }
    }

    // A draft that ends because the image changed writes nothing of the old image onto the new one: the next image
    // opens fitted, as it does with no draft.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2CancelOnImageChangeKeepsNothingOld() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        fix2Start(.custom, controller)
        try context.perform("viewer.crop.menu")
        controller.canvas.magnify(by: 0.4, at: CGPoint(x: 300, y: 200))
        try context.perform("command.next.menu")
        try await waitUntil("next image shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL?.resolvingSymlinksInPath() == context.second.resolvingSymlinksInPath()
                && controller.session.imageStatus == .showing && controller.canvas.hasImage
        }
        #expect(!controller.session.hasCropDraft)
        let shown = fix2View(controller)
        #expect(shown.mode == .fit)
        #expect(controller.route(.fit, from: .menu))
        #expect(fix2View(controller) == shown, "the new image is fitted")
    }

    // opus M1: in Annotate Mode and while Undo/Redo are blocked, the items carry the plain titles, never a crop's.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2TitlesArePlainOutsideTheViewerUndo() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let zh = Locale.current.language.languageCode?.identifier == "zh"
        let plainUndo = zh ? "撤销" : "Undo", plainRedo = zh ? "重做" : "Redo"
        try context.perform("viewer.crop.menu")
        try fix2SelectMiddle(controller)
        (try #require(controller.cropBar.acceptKeyView as? NSButton)).performClick(nil)
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(controller.validateMenuItem(undo))
        #expect(undo.title == (zh ? "撤销裁剪" : "Undo Crop"), "viewer: the crop's title")
        controller.editState.prompting = true
        _ = controller.validateMenuItem(undo)
        _ = controller.validateMenuItem(redo)
        controller.editState.prompting = false
        #expect(undo.title == plainUndo, "blocked: plain Undo")
        #expect(redo.title == plainRedo, "blocked: plain Redo")
        #expect(controller.validateMenuItem(undo))
        #expect(undo.title == (zh ? "撤销裁剪" : "Undo Crop"))
        controller.enterAnnotateMode()
        try await waitUntil("Annotate Mode") { controller.session.isAnnotating }
        context.mark()
        #expect(controller.validateMenuItem(undo), "the mark can be undone")
        _ = controller.validateMenuItem(redo)
        #expect(undo.title == plainUndo, "Annotate Mode: plain Undo")
        #expect(redo.title == plainRedo, "Annotate Mode: plain Redo")
    }

    // opus M2: with the Inspector open and Cancel or Accept focused, one bare Esc through the window cancels the
    // draft. Tab, Shift-Tab, Space and Return through the window keep the bar's own behaviour.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2EscapeWithInspectorCancelsOnce() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        #expect(controller.route(.inspector, from: .menu))
        try #require(controller.inspectorVisible)
        let cancel = try #require(controller.cropBar.cancelKeyView as? NSButton)
        let accept = try #require(controller.cropBar.acceptKeyView as? NSButton)
        for (button, name) in [(cancel, "Cancel"), (accept, "Accept")] {
            try context.perform("viewer.crop.menu")
            #expect(window.makeFirstResponder(button))
            window.sendEvent(try fix2Key(window, 53, "\u{1b}"))
            fix2ToolsBack(controller, "Inspector open, \(name) focused: one Esc")
            #expect(controller.session.editRecipe.crop == nil)
        }
        try context.perform("viewer.crop.menu")
        #expect(window.makeFirstResponder(accept))
        window.sendEvent(try fix2Key(window, 48, "\t"))
        #expect(window.firstResponder === controller.canvas, "Tab from Accept goes to the canvas")
        window.sendEvent(try fix2Key(window, 48, "\t"))
        #expect(window.firstResponder === cancel, "Tab from the canvas goes to Cancel")
        window.sendEvent(try fix2Key(window, 48, "\u{19}", modifiers: .shift))
        #expect(window.firstResponder === controller.canvas, "Shift-Tab from Cancel goes to the canvas")
        #expect(window.makeFirstResponder(cancel))
        window.sendEvent(try fix2Key(window, 49, " "))
        fix2ToolsBack(controller, "Inspector open, Space on Cancel")
        try context.perform("viewer.crop.menu")
        try fix2SelectMiddle(controller)
        #expect(window.makeFirstResponder(accept))
        window.sendEvent(try fix2Key(window, 36, "\r"))
        #expect(!controller.session.hasCropDraft && controller.session.editRecipe.crop != nil,
                "Inspector open, Return on Accept accepts")
    }

    // gpt M2, opus M5: closing the window with a draft open retires the draft, the bar and recognition, with no
    // late callback.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2WindowCloseRetiresTheDraft() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let calls = Fix2Calls()
        controller.selectTextAdapter.recognise = { _, _ in
            await calls.record()
            return TextRecognitionResult(text: "", characterCount: 0, engine: .onDevice, isEmpty: true, lines: [])
        }
        try context.perform("viewer.crop.menu")
        #expect(controller.session.hasCropDraft && !controller.cropBar.isHidden)
        try #require(controller.window).close()
        #expect(!controller.session.hasCropDraft, "closed: draft ended")
        #expect(controller.cropBar.isHidden, "closed: bar hidden")
        var late = 0
        let sync = controller.canvas.onCropChange
        controller.canvas.onCropChange = { late += 1; sync?() }
        try await fix2Drain()
        #expect(late == 0, "no crop change after the close")
        #expect(controller.selectTextAdapter.recognitionTask == nil, "no recognition pass after the close")
        #expect(await calls.count == 0, "nothing recognised after the close")
        #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
    }

    // opus M5: a draft ended by opening a folder leaves focus where the grid puts it with no draft; a draft that
    // ends in the viewer gives back the key loop from before it.
    @Test(.timeLimit(.minutes(3))) func issue1050CropFix2GridAndKeyLoopAfterTheDraft() async throws {
        func gridFocus(draft: Bool) async throws -> (Bool, FocusContext) {
            let context = try await Issue690Context()
            defer { context.close() }
            let controller = try await context.open()
            let window = try #require(controller.window)
            let grid = try #require(issue1221Views(GridBrowserView.self, in: window.contentView).first)
            var scanCompleted = false
            var scanNumber: Int?
            controller.folderOpenLifecycleObserver = { event in
                guard event.task == "scan" else { return }
                if event.kind == .entered, scanNumber == nil { scanNumber = event.number }
                if event.kind == .completed, event.number == scanNumber { scanCompleted = true }
            }
            defer { controller.folderOpenLifecycleObserver = nil }
            if draft {
                let loop = fix2KeyLoop(controller.canvas)
                try context.perform("viewer.crop.menu")
                try fix2Cancel(controller)
                #expect(fix2KeyLoop(controller.canvas) == loop, "the key loop after Cancel is the one from before")
                try context.perform("viewer.crop.menu")
            }
            controller.openGrantedFolder(context.folder)
            try await waitUntil("folder scan completed") { scanCompleted }
            try await waitUntil("folder grid shown") { controller.gridShellVisible && controller.gridSearchAvailable }
            try await fix2Drain()
            #expect(!controller.session.hasCropDraft && controller.cropBar.isHidden)
            let gridFocused = window.firstResponder === grid.collectionView
            #expect(gridFocused, "the completed folder scan focuses its grid")
            #expect(controller.session.inspectorFocus.focus == .canvas)
            return (gridFocused, controller.session.inspectorFocus.focus)
        }
        let plain = try await gridFocus(draft: false)
        let drafted = try await gridFocus(draft: true)
        #expect(drafted.0 == plain.0, "first responder as with no draft")
        #expect(drafted.1 == plain.1, "Session focus as with no draft")
    }
}
