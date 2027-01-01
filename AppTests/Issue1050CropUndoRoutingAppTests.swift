import AppKit
import MadoApplication
import MadoCore
import MadoMacUI
import Testing

// #1050 slice 2, fix round 2 (device run i1050-smoke-20270101b): after an accepted crop the open Edit menu said
// "Undo Undo Crop". NSWindow answered undo:/redo: itself in the viewer, so neither the window controller's titles nor
// its guards (crop draft, held save, departure alert) were reached. These tests go through the real main menu's
// nil-targeted Undo/Redo items and the window's real responder chain only: the target is whatever answers first
// from the first responder (CommandWindow's own responds(to:) decides), validated as NSMenu validates it, and ⌘Z /
// ⇧⌘Z pick their item by key equivalent from the main menu. They never call the controller's validateMenuItem,
// undo or redo. (MadoAppTests is not a hosted App run, so the window cannot become key: NSMenu.update() and
// NSMenu.performKeyEquivalent would find no key window to send to. This resolves the target the same way, from
// this window.)

private let undoSelector = NSSelectorFromString("undo:")
private let redoSelector = NSSelectorFromString("redo:")

/// The object AppKit sends a nil-targeted action of the key window to: the first responder in the chain from the
/// first responder that responds to it, then the window's delegate, then the application and its delegate.
@MainActor private func cropUndoTarget(_ window: NSWindow, _ action: Selector) -> AnyObject? {
    var responder: NSResponder? = window.firstResponder
    while let current = responder {
        if current.responds(to: action) { return current }
        responder = current.nextResponder
    }
    if let delegate = window.delegate, delegate.responds(to: action) { return delegate }
    if NSApp.responds(to: action) { return NSApp }
    if let delegate = NSApp.delegate, delegate.responds(to: action) { return delegate }
    return nil
}

/// Validates the item as NSMenu does: validateMenuItem(_:) if the target has it, else validateUserInterfaceItem(_:);
/// no target, off. Returns whether it is enabled; the target may retitle the item.
@MainActor private func cropUndoValidate(_ window: NSWindow, _ item: NSMenuItem) -> (AnyObject, Bool)? {
    guard let action = item.action, let target = cropUndoTarget(window, action) else { return nil }
    if let validation = target as? NSMenuItemValidation { return (target, validation.validateMenuItem(item)) }
    if let validation = target as? NSUserInterfaceValidations { return (target, validation.validateUserInterfaceItem(item)) }
    return (target, true)
}

/// The real Edit menu's Undo and Redo, validated through the window's chain as AppKit does before showing the menu.
@MainActor private struct CropUndoEditMenu {
    let window: NSWindow, undo: NSMenuItem, redo: NSMenuItem
    init(_ window: NSWindow) throws {
        self.window = window
        let main = try #require(NSApp.mainMenu)
        let menu = try #require(main.items.compactMap(\.submenu).first { $0.items.contains { $0.action == undoSelector } },
                                "the Edit menu")
        undo = try #require(menu.items.first { $0.action == undoSelector })
        redo = try #require(menu.items.first { $0.action == redoSelector })
        #expect(undo.target == nil && redo.target == nil, "nil-targeted, as AppKit sends them")
    }
    /// Titles and enabled states as the open menu shows them.
    func shown() -> (undo: String, undoOn: Bool, redo: String, redoOn: Bool) {
        let undoOn = cropUndoValidate(window, undo)?.1 ?? false
        let redoOn = cropUndoValidate(window, redo)?.1 ?? false
        return (undo.title, undoOn, redo.title, redoOn)
    }
}

/// ⌘Z (or ⇧⌘Z): the main-menu item with that key equivalent, validated and sent as NSMenu sends it.
@MainActor private func cropUndoPress(_ window: NSWindow, shift: Bool = false) throws {
    func all(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(all) ?? []) } }
    let mask: NSEvent.ModifierFlags = shift ? [.command, .shift] : [.command]
    let items = all(try #require(NSApp.mainMenu)).filter {
        $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == mask
    }
    let item = try #require(items.first, "one main-menu item for \(shift ? "⇧⌘Z" : "⌘Z")")
    #expect(items.count == 1)
    #expect(item.action == (shift ? redoSelector : undoSelector))
    guard let (target, enabled) = cropUndoValidate(window, item), enabled else { return }
    _ = NSApp.sendAction(try #require(item.action), to: target, from: item)
}

/// Opens the viewer window, the canvas focused.
@MainActor private func cropUndoKeyWindow(_ context: Issue690Context) async throws -> (CanvasWindowController, NSWindow) {
    let controller = try await context.open()
    let window = try #require(controller.window)
    _ = window.makeFirstResponder(controller.canvas)
    try #require(window.firstResponder === controller.canvas)
    return (controller, window)
}

@MainActor private func cropUndoSelectMiddle(_ controller: CanvasWindowController) throws {
    let frame = controller.canvas.backdropFrame
    let start = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width / 4, y: frame.sourceSize.height / 4))
    let end = frame.transform.imageToView(CGPoint(x: frame.sourceSize.width * 3 / 4,
                                                  y: frame.sourceSize.height * 3 / 4))
    #expect(try controller.canvas.selectInternalCrop(from: start, to: end))
}

/// Crop… from the menu once the shown frame is current (a rotation re-renders it), a box in the middle, Accept.
@MainActor private func cropUndoAccept(_ context: Issue690Context, _ controller: CanvasWindowController) async throws {
    try await cropUndoBegin(context, controller)
    try cropUndoSelectMiddle(controller)
    (try #require(controller.cropBar.acceptKeyView as? NSButton)).performClick(nil)
    #expect(!controller.session.hasCropDraft && controller.session.editRecipe.crop != nil, "the crop was accepted")
}

/// Crop… from the menu once a draft can open, and a box in the middle.
@MainActor private func cropUndoBegin(_ context: Issue690Context, _ controller: CanvasWindowController) async throws {
    try await waitUntil("a crop draft can open", timeout: .seconds(30)) { controller.canvas.canBeginInternalCrop }
    try context.perform("viewer.crop.menu")
    try #require(controller.session.hasCropDraft, "the draft opened")
}

/// The App's own catalog for one language, read without changing the process language.
@MainActor private func cropUndoCatalog(_ locale: String) throws -> (String) -> String {
    let appURL = Bundle(for: ExportOptionsSheet.self).bundleURL
        .deletingLastPathComponent().appendingPathComponent("Mado.app")
    let app = try #require(Bundle(url: appURL))
    let bundle = try #require(app.url(forResource: locale, withExtension: "lproj").flatMap(Bundle.init(url:)))
    return { bundle.localizedString(forKey: $0, value: nil, table: "Localizable") }
}

@MainActor @Suite(.serialized) struct Issue1050CropUndoRoutingAppTests {
    // Titles in the open Edit menu: exactly "Undo Crop" / "Redo Crop" for a crop, today's titles for a rotation and a
    // flip, the plain ones with nothing to undo (after an image change) and in Annotate Mode.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoMenuTitlesThroughTheEditMenu() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        let manager = try #require(window.undoManager)
        let edit = try CropUndoEditMenu(window)
        let plainUndo = String(localized: "Undo"), plainRedo = String(localized: "Redo")

        var shown = edit.shown()
        #expect(shown.undo == plainUndo && !shown.undoOn, "nothing to undo yet")

        try context.perform("viewer.rotate-right.menu")
        shown = edit.shown()
        #expect(shown.undo == manager.undoMenuItemTitle && shown.undoOn, "rotation: today's title")
        #expect(shown.undo.contains(String(localized: "Rotate Right")))
        try context.perform("viewer.flip-horizontal.menu")
        shown = edit.shown()
        #expect(shown.undo == manager.undoMenuItemTitle && shown.undoOn, "flip: today's title")
        #expect(shown.undo.contains(String(localized: "Flip Horizontal")))

        try await cropUndoAccept(context, controller)
        let cropped = controller.session.editRecipe
        shown = edit.shown()
        #expect(shown.undo == String(localized: "Undo Crop") && shown.undoOn, "after a crop: \(shown.undo)")

        try cropUndoPress(window)
        #expect(controller.session.editRecipe.crop == nil, "⌘Z undid the crop")
        #expect(controller.session.editRecipe.orientation.isMirrored, "and only the crop")
        shown = edit.shown()
        #expect(shown.redo == String(localized: "Redo Crop") && shown.redoOn, "after undo: \(shown.redo)")
        #expect(shown.undo == manager.undoMenuItemTitle && shown.undo.contains(String(localized: "Flip Horizontal")),
                "the flip is next: \(shown.undo)")

        try cropUndoPress(window, shift: true)
        #expect(controller.session.editRecipe == cropped, "⇧⌘Z redid the crop")
        shown = edit.shown()
        #expect(shown.undo == String(localized: "Undo Crop"), "after redo: \(shown.undo)")
        #expect(shown.redo == plainRedo && !shown.redoOn, "nothing to redo: \(shown.redo)")

        context.ui.answer = .discard
        try context.perform("command.next.menu")
        try await waitUntil("next image shown", timeout: .seconds(60)) {
            controller.session.imageLoader.fileURL?.resolvingSymlinksInPath() == context.second.resolvingSymlinksInPath()
                && controller.session.imageStatus == .showing && controller.canvas.hasImage
        }
        _ = window.makeFirstResponder(controller.canvas)
        shown = edit.shown()
        #expect(shown.undo == plainUndo && !shown.undoOn, "another image: plain Undo, off: \(shown.undo)")
        #expect(shown.redo == plainRedo && !shown.redoOn, "another image: plain Redo, off: \(shown.redo)")

        try await cropUndoAccept(context, controller)
        controller.enterAnnotateMode()
        try await waitUntil("Annotate Mode") { controller.session.isAnnotating }
        context.mark()
        shown = edit.shown()
        #expect(shown.undo == plainUndo && shown.undoOn, "Annotate Mode: plain Undo for the mark: \(shown.undo)")
        #expect(shown.redo == plainRedo, "Annotate Mode: plain Redo: \(shown.redo)")
    }

    // The zh titles come from the App's catalog, read without changing the system language.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoMenuTitlesInChineseFromTheCatalog() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        controller.localizeUndoTitle = try cropUndoCatalog("zh-Hans")
        let edit = try CropUndoEditMenu(window)

        var shown = edit.shown()
        #expect(shown.undo == "撤销" && shown.redo == "重做", "nothing to undo: \(shown.undo) \(shown.redo)")
        try await cropUndoAccept(context, controller)
        shown = edit.shown()
        #expect(shown.undo == "撤销裁剪", "after a crop: \(shown.undo)")
        try cropUndoPress(window)
        #expect(controller.session.editRecipe.crop == nil)
        shown = edit.shown()
        #expect(shown.redo == "重做裁剪", "after undo: \(shown.redo)")
        #expect(shown.undo == "撤销", "nothing left to undo: \(shown.undo)")
        try cropUndoPress(window, shift: true)
        #expect(controller.session.editRecipe.crop != nil)
        controller.enterAnnotateMode()
        try await waitUntil("Annotate Mode") { controller.session.isAnnotating }
        context.mark()
        shown = edit.shown()
        #expect(shown.undo == "撤销" && shown.redo == "重做", "Annotate Mode: \(shown.undo) \(shown.redo)")
    }

    // With a crop draft open, ⌘Z and ⇧⌘Z change nothing: not the earlier rotation, not an earlier crop, not the
    // draft; the items are off with the plain titles.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoKeysChangeNothingWithADraftOpen() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        let edit = try CropUndoEditMenu(window)
        try context.perform("viewer.rotate-right.menu")
        try context.perform("viewer.rotate-right.menu")
        try cropUndoPress(window)
        #expect(controller.session.editRecipe.orientation.quarterTurns == 1, "setup: one rotation undone, one redoable")
        try await cropUndoAccept(context, controller)
        try context.perform("viewer.rotate-left.menu")
        try cropUndoPress(window)
        let before = controller.session.editRecipe
        #expect(before.crop != nil && before.orientation.quarterTurns == 1, "setup: a crop under a redoable rotation")

        try await cropUndoBegin(context, controller)
        try cropUndoSelectMiddle(controller)
        let draft = controller.session.pendingCrop
        let shown = edit.shown()
        #expect(!shown.undoOn && !shown.redoOn, "both off with a draft open")
        #expect(shown.undo == String(localized: "Undo") && shown.redo == String(localized: "Redo"),
                "plain titles with a draft open: \(shown.undo) \(shown.redo)")
        try cropUndoPress(window)
        #expect(controller.session.editRecipe == before, "⌘Z left the recipe alone")
        #expect(controller.session.hasCropDraft && controller.session.pendingCrop == draft, "⌘Z: the draft is unchanged")
        try cropUndoPress(window, shift: true)
        #expect(controller.session.editRecipe == before, "⇧⌘Z left the recipe alone")
        #expect(controller.session.hasCropDraft && controller.session.pendingCrop == draft, "⇧⌘Z: the draft is unchanged")
    }

    // While a Save Copy is written, and while the departure alert is up, ⌘Z and ⇧⌘Z change nothing.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoKeysChangeNothingWhileHeldOrDeparting() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        let edit = try CropUndoEditMenu(window)
        controller.editedCopyFeedback = { _ in }
        try context.perform("viewer.rotate-right.menu")
        try await cropUndoAccept(context, controller)
        try context.perform("viewer.rotate-right.menu")
        try cropUndoPress(window)
        let before = controller.session.editRecipe

        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, _ in if step == .move { await hold.wait() } }
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        try await waitUntil("writer held", timeout: .seconds(30)) { await hold.entered }
        var shown = edit.shown()
        #expect(!shown.undoOn && !shown.redoOn, "both off while the copy is written")
        #expect(shown.undo == String(localized: "Undo") && shown.redo == String(localized: "Redo"),
                "plain titles while held: \(shown.undo) \(shown.redo)")
        try cropUndoPress(window)
        #expect(controller.session.editRecipe == before, "held save, ⌘Z: the recipe being written is unchanged")
        try cropUndoPress(window, shift: true)
        #expect(controller.session.editRecipe == before, "held save, ⇧⌘Z: the recipe being written is unchanged")
        await hold.release()
        _ = await task.value
        controller.editedCopyWriterHook = nil

        context.ui.answer = nil
        context.ui.pending = nil
        controller.openInput([context.second])
        try await waitUntil("departure alert up") { controller.departureAlertShown }
        shown = edit.shown()
        #expect(!shown.undoOn && !shown.redoOn, "both off while the departure alert is up")
        try cropUndoPress(window)
        #expect(controller.session.editRecipe == before, "departure alert, ⌘Z: the recipe is unchanged")
        try cropUndoPress(window, shift: true)
        #expect(controller.session.editRecipe == before, "departure alert, ⇧⌘Z: the recipe is unchanged")
        let reply = try #require(context.ui.pending)
        context.ui.pending = nil
        reply(.cancel)
        try await waitUntil("alert answered") { !controller.departureAlertShown }
        #expect(controller.session.editRecipe == before, "Cancel keeps every edit")
    }

    // Typing undo stays the text's in a mark's text.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoTypingUndoStaysWithTheMarkText() async throws {
        let context = try await Issue690Context(size: page39Size)
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        controller.enterAnnotateMode()
        try await waitUntil("Annotate Mode") { controller.session.isAnnotating }
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 600, y: 400))
        try context.type("abc")
        let overlay = try context.overlay()
        let field = try #require(overlay.textEditor)
        try #require(overlay.isEditingText && field.stringValue == "abc")
        try #require(window.firstResponder is NSTextView, "the field editor is typing")
        let marks = context.marks()
        try #require(marks.count == 1)
        try cropUndoPress(window)
        #expect(field.stringValue == "", "⌘Z took the typed characters back")
        #expect(overlay.isEditingText && context.marks() == marks, "the marks are untouched")
        try cropUndoPress(window, shift: true)
        #expect(field.stringValue == "abc", "⇧⌘Z brought them back")
        #expect(context.marks() == marks)
    }

    // Typing undo stays the text's in the grid's search field; the viewer's rotation is not undone.
    @Test(.timeLimit(.minutes(3))) func issue1050CropUndoTypingUndoStaysWithTheGridSearch() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let (controller, window) = try await cropUndoKeyWindow(context)
        try context.perform("viewer.rotate-right.menu")
        let turned = controller.session.editRecipe
        controller.showGrid()
        let shell = try #require(window.contentView?.subviews.compactMap { $0 as? GridShellView }.first)
        #expect(controller.route(.search, from: .key))
        let editor = try #require(shell.searchField.currentEditor() as? NSTextView)
        try #require(window.firstResponder === editor)
        try context.type("ca")
        try #require(shell.searchField.stringValue == "ca")
        try cropUndoPress(window)
        #expect(shell.searchField.stringValue == "", "⌘Z undid the search typing")
        try cropUndoPress(window, shift: true)
        #expect(shell.searchField.stringValue == "ca", "⇧⌘Z redid it")
        #expect(controller.session.editRecipe == turned, "the rotation was never undone")
    }
}
