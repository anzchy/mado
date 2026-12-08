import AppKit
import Testing
import MadoCore
import MadoApplication
import MadoMacUI

// #1048 fix1 (gpt F1): Edit › Undo/Redo outside Annotate Mode undo and redo a rotation, through the window
// controller's own undo:/redo: and their validation as well as through the nil-targeted Edit menu item; Annotate
// Mode keeps its marks' undo. (gpt M2 / opus M1, owner 2026-12-08): Rotate Left ⌘R, Rotate Right ⌥⌘R, as in Photos.

@MainActor private func issue1048Turns(_ controller: CanvasWindowController) -> Int {
    controller.session.editRecipe.orientation.quarterTurns
}

/// Edit › Undo or Redo of the real main menu sent the way AppKit sends a nil-targeted action to the key window: the
/// first responder in the chain that answers it, validated first. Returns whether it was enabled.
@MainActor private func issue1048EditMenu(_ name: String, window: NSWindow) throws -> Bool {
    let action = NSSelectorFromString(name)
    let items = (NSApp.mainMenu?.items ?? []).flatMap { $0.submenu?.items ?? [] }
    let item = try #require(items.first { $0.action == action }, "Edit › \(name)")
    #expect(item.target == nil)
    var responder: NSResponder? = window.firstResponder
    while let current = responder, !current.responds(to: action) { responder = current.nextResponder }
    let target = try #require(responder, "something in the window's responder chain answers \(name)")
    let enabled = (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
    if enabled { _ = target.perform(action, with: item) }
    return enabled
}

@MainActor @Suite(.serialized) struct Issue1048RotateUndoTests {
    @Test(.timeLimit(.minutes(3))) func issue1048Fix1UndoControllerActionsReachTheRotation() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "z")
        #expect(!controller.validateMenuItem(undo) && !controller.validateMenuItem(redo), "nothing to undo yet")

        try context.perform("viewer.rotate-right.menu")
        try context.perform("viewer.rotate-right.menu")
        #expect(issue1048Turns(controller) == 2)
        #expect(controller.validateMenuItem(undo), "Undo is on after a rotation")
        #expect(!controller.validateMenuItem(redo))

        controller.undo(undo)
        #expect(issue1048Turns(controller) == 1, "one step per rotation")
        #expect(controller.validateMenuItem(redo))
        controller.undo(undo)
        #expect(issue1048Turns(controller) == 0, "back to the Orientation before the first rotation")
        #expect(!controller.validateMenuItem(undo) && controller.validateMenuItem(redo))

        controller.redo(redo)
        #expect(issue1048Turns(controller) == 1, "Redo puts the rotation back")
        controller.redo(redo)
        #expect(issue1048Turns(controller) == 2)
        #expect(!controller.validateMenuItem(redo))
    }

    @Test(.timeLimit(.minutes(3))) func issue1048Fix1UndoEditMenuReachesTheRotation() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        _ = window.makeFirstResponder(controller.canvas)

        try context.perform("viewer.rotate-left.menu")
        #expect(issue1048Turns(controller) == 3)
        #expect(try issue1048EditMenu("undo:", window: window), "Edit › Undo is enabled after a rotation")
        #expect(issue1048Turns(controller) == 0)
        #expect(try issue1048EditMenu("redo:", window: window), "Edit › Redo is enabled after Undo")
        #expect(issue1048Turns(controller) == 3)
    }

    @Test(.timeLimit(.minutes(3))) func issue1048Fix1UndoAnnotateModeKeepsItsMarksUndo() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "z")
        try context.perform("viewer.rotate-right.menu")
        #expect(issue1048Turns(controller) == 1)

        controller.enterAnnotateMode()
        #expect(controller.session.isAnnotating)
        #expect(!controller.validateMenuItem(undo), "without marks, Annotate Mode has nothing to undo; the rotation is not reachable")
        context.mark()
        #expect(controller.validateMenuItem(undo))
        controller.undo(undo)
        #expect(controller.session.annotateMode?.document.marks.isEmpty == true, "Undo removed the mark")
        #expect(issue1048Turns(controller) == 1, "and left the rotation alone")

        context.ui.answer = .discard
        try context.key("\u{1b}", code: 53)
        try await waitUntil("left Annotate Mode") { !controller.session.isAnnotating }
        #expect(controller.validateMenuItem(undo), "the rotation can be undone again after leaving")
        controller.undo(undo)
        #expect(issue1048Turns(controller) == 0)
    }

    @Test(.timeLimit(.minutes(3))) func issue1048Fix1KeysRotateLikePhotos() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        _ = try await context.open()
        let left = try context.item("viewer.rotate-left.menu"), right = try context.item("viewer.rotate-right.menu")
        #expect(left.keyEquivalent == "r" && left.keyEquivalentModifierMask == [.command], "Rotate Left is ⌘R")
        #expect(right.keyEquivalent == "r" && right.keyEquivalentModifierMask == [.option, .command],
                "Rotate Right is ⌥⌘R")
    }
}
