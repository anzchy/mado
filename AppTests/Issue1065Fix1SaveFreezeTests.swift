import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoInfrastructure

/// Holds a Save Copy's writer at one step until the test releases it (#1065 fix round 1).
actor Issue1065Hold {
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var entered = false
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}

let issue1065RightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)

/// The shown file, compared by resolved path (←/→ load from the folder scan's `/private/var` spelling).
@MainActor func issue1065Showing(_ context: Issue690Context, _ url: URL) -> Bool {
    context.controller.session.imageLoader.fileURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
}

/// #1065 fix round 1, finding 1 (P5-07, EDIT-06): no edit lands while a Save Copy is written, and an edit that
/// reaches the session after 保存副本 was answered is never dropped by that departure.
@MainActor @Suite(.serialized) struct Issue1065Fix1SaveFreezeTests {
    /// Rotate, flip and Undo are off while a Save Copy runs, from the menu and when called directly.
    @Test(.timeLimit(.minutes(3))) func issue1065FixEditCommandsOffWhileSaveCopyRuns() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, _ in if step == .move { await hold.wait() } }
        controller.requestSaveEditedCopy()
        let task = try #require(controller.editedCopyTask)
        try await waitUntil("writer held", timeout: .seconds(30)) { await hold.entered }
        #expect(!controller.canRotateFromMenu)
        #expect(!controller.canFlipFromMenu)
        #expect(try !context.enabled("viewer.rotate-right.menu"))
        #expect(try !context.enabled("viewer.flip-horizontal.menu"))
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "")
        #expect(!controller.validateMenuItem(undo), "Undo would change the recipe being written")
        #expect(!controller.canEnterAnnotateFromMenu)
        controller.rotate(.right, actionName: "Rotate Right")
        controller.flip(.horizontal, actionName: "Flip Horizontal")
        controller.undo(nil)
        #expect(controller.session.editRecipe == EditRecipe(orientation: Orientation(quarterTurns: 1)))
        await hold.release()
        _ = await task.value
        #expect(controller.canRotateFromMenu, "on again once the copy is written")
    }

    /// 保存副本 on a departure: an edit that reaches the session while the copy is written keeps the window on the
    /// image with every edit, and the alert asks again.
    @Test(.timeLimit(.minutes(3))) func issue1065FixEditDuringDepartureSaveStaysAndAsksAgain() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, _ in if step == .move { await hold.wait() } }
        try context.arrow(issue1065RightArrow)
        try #require(context.ui.prompts.count == 1)
        context.ui.pending?(.save)
        try await waitUntil("departure save held", timeout: .seconds(30)) { await hold.entered }
        #expect(!controller.canRotateFromMenu, "edits wait while the departure's copy is written")
        // An edit that still reaches the session (not through the menu) while the copy is written.
        controller.session.rotate(.right, undoManager: controller.window?.undoManager, actionName: "Rotate Right")
        await hold.release()
        try await waitUntil("save finished", timeout: .seconds(30)) { controller.editedCopyTask == nil }
        try await context.settle()
        #expect(context.exists("a-edited.png"))
        #expect(issue1065Showing(context, context.first), "the departure did not leave over the newer edit")
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 2))
        #expect(controller.editSessionSnapshot?.isDirty == true)
        #expect(context.ui.prompts.count == 2, "asked again about the newer edit")
    }
}
