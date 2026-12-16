import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoInfrastructure

/// #1065 fix round 2 (P5-07, EDIT-06, device smoke 20261215-i1065-EDIT-06): once a departure has ended, whatever its
/// ending, the window's edit commands are on again and an edit lands.
@MainActor @Suite(.serialized) struct Issue1065Fix2ReleaseTests {
    /// Every edit gate the departure holds, each named so a failure says which one stayed shut.
    private func expectEditsReleased(_ context: Issue690Context, _ when: String,
                                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        let controller = context.controller!
        #expect(!controller.editState.prompting, "prompting \(when)", sourceLocation: sourceLocation)
        #expect(!controller.editState.departing, "departing \(when)", sourceLocation: sourceLocation)
        #expect(!controller.editState.bypassGate, "bypassGate \(when)", sourceLocation: sourceLocation)
        #expect(controller.editedCopyTask == nil, "editedCopyTask \(when)", sourceLocation: sourceLocation)
        #expect(controller.editedCopyInFlight == nil, "editedCopyInFlight \(when)", sourceLocation: sourceLocation)
        #expect(!controller.editsHeldForSave, "editsHeldForSave \(when)", sourceLocation: sourceLocation)
        #expect(controller.window?.attachedSheet == nil, "sheet \(when)", sourceLocation: sourceLocation)
        #expect(controller.canvas.hasImage, "canvas.hasImage \(when)", sourceLocation: sourceLocation)
        #expect(!controller.canvas.isHidden, "canvas hidden \(when)", sourceLocation: sourceLocation)
        #expect(!controller.gridShellVisible, "grid shown \(when)", sourceLocation: sourceLocation)
        #expect(controller.session.imageLoader.presented != nil, "presented \(when)", sourceLocation: sourceLocation)
        #expect(controller.session.canEditRecipe(formatIdentifier: controller.canvas.formatIdentifier),
                "session.canEditRecipe \(when)", sourceLocation: sourceLocation)
        #expect(controller.canRotateFromMenu, "canRotateFromMenu \(when)", sourceLocation: sourceLocation)
        #expect(controller.canFlipFromMenu, "canFlipFromMenu \(when)", sourceLocation: sourceLocation)
        #expect(try context.enabled("viewer.rotate-left.menu"), "Rotate Left menu \(when)", sourceLocation: sourceLocation)
        #expect(try context.enabled("viewer.rotate-right.menu"), "Rotate Right menu \(when)", sourceLocation: sourceLocation)
        #expect(try context.enabled("viewer.flip-horizontal.menu"), "Flip menu \(when)", sourceLocation: sourceLocation)
        #expect(controller.canEnterAnnotateFromMenu, "Annotate entry \(when)", sourceLocation: sourceLocation)
    }

    /// A rotation from the menu lands on the shown image, and Undo then Redo take it back and forth.
    private func expectRotationLands(_ context: Issue690Context, _ when: String,
                                     sourceLocation: SourceLocation = #_sourceLocation) throws {
        let controller = context.controller!
        let before = controller.session.editRecipe.orientation
        try context.perform("viewer.rotate-right.menu")
        #expect(controller.session.editRecipe.orientation == before.rotatedRight(), "rotation landed \(when)",
                sourceLocation: sourceLocation)
        let undo = NSMenuItem(title: "Undo", action: #selector(CanvasWindowController.undo(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(undo), "Undo on \(when)", sourceLocation: sourceLocation)
        controller.undo(nil)
        #expect(controller.session.editRecipe.orientation == before, "undone \(when)", sourceLocation: sourceLocation)
        let redo = NSMenuItem(title: "Redo", action: #selector(CanvasWindowController.redo(_:)), keyEquivalent: "")
        #expect(controller.validateMenuItem(redo), "Redo on \(when)", sourceLocation: sourceLocation)
        controller.redo(nil)
        #expect(controller.session.editRecipe.orientation == before.rotatedRight(), "redone \(when)",
                sourceLocation: sourceLocation)
    }

    /// The device repro: rotate a.png, → , 不保存, land on b.png: b.png rotates; back on a.png (clean) it rotates too.
    @Test(.timeLimit(.minutes(3))) func issue1065Fix2DontSaveReleasesEdits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        try context.perform("viewer.rotate-left.menu")
        try context.arrow(issue1065RightArrow)
        try #require(context.alerts.count == 1)
        context.answerAlert(.discard)
        try await waitUntil("b.png shown", timeout: .seconds(30)) {
            issue1065Showing(context, context.second) && controller.session.imageStatus == .showing
        }
        try await context.settle()
        try expectEditsReleased(context, "on b.png after 不保存")
        try expectRotationLands(context, "on b.png after 不保存")
        controller.undo(nil)
        try context.arrow(String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        try await waitUntil("a.png shown", timeout: .seconds(30)) {
            issue1065Showing(context, context.first) && controller.session.imageStatus == .showing
        }
        try await context.settle()
        #expect(context.alerts.count == 1, "b.png was clean: no second alert")
        try expectEditsReleased(context, "back on a.png after 不保存")
        try expectRotationLands(context, "back on a.png after 不保存")
    }

    /// The App's pipeline keeps thumbnails on disk (`AppDelegate`): a.png and b.png shown again after a departure
    /// come back from that cache and must stay rotatable. Device run 20261215-i1065-EDIT-06 (en, en2).
    @Test(.timeLimit(.minutes(3)), arguments: [AnnotateLeaveChoice.discard, .save])
    func issue1065Fix2DiskCachedImagesStayEditable(choice: AnnotateLeaveChoice) async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let thumbnails = ThumbnailDiskCache(directory: context.base.appendingPathComponent("Thumbnails"))
        let controller = try await context.open(fakeUI: false, pipeline: ImageIOPipeline(thumbnailCache: thumbnails))
        controller.editedCopyFeedback = { _ in }
        try await context.settle()
        try expectEditsReleased(context, "on a.png at first")
        try context.perform("viewer.rotate-left.menu")
        try context.arrow(issue1065RightArrow)
        try #require(context.alerts.count == 1)
        context.answerAlert(choice)
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            issue1065Showing(context, context.second) && controller.session.imageStatus == .showing
                && controller.editedCopyTask == nil
        }
        try await context.settle()
        try expectEditsReleased(context, "on b.png after \(choice)")
        try expectRotationLands(context, "on b.png after \(choice)")
        controller.undo(nil)
        try context.arrow(String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        try await waitUntil("a.png shown", timeout: .seconds(30)) {
            issue1065Showing(context, context.first) && controller.session.imageStatus == .showing
        }
        try await context.settle()
        #expect(controller.canvas.formatIdentifier == "public.png", "a.png's type after the cache served it")
        try expectEditsReleased(context, "back on a.png after \(choice)")
        try expectRotationLands(context, "back on a.png after \(choice)")
    }

    /// The cause without any departure: plain → then ← brings a.png back from the disk cache, and it must still be a
    /// rotatable PNG.
    @Test(.timeLimit(.minutes(3))) func issue1065Fix2DiskCachedImageEditableWithoutEdits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let thumbnails = ThumbnailDiskCache(directory: context.base.appendingPathComponent("Thumbnails"))
        let controller = try await context.open(fakeUI: false, pipeline: ImageIOPipeline(thumbnailCache: thumbnails))
        try context.arrow(issue1065RightArrow)
        try await waitUntil("b.png shown", timeout: .seconds(30)) {
            issue1065Showing(context, context.second) && controller.session.imageStatus == .showing
        }
        try context.arrow(String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        try await waitUntil("a.png shown", timeout: .seconds(30)) {
            issue1065Showing(context, context.first) && controller.session.imageStatus == .showing
        }
        try await context.settle()
        #expect(context.alerts.isEmpty, "nothing was edited")
        #expect(controller.canvas.formatIdentifier == "public.png", "a.png's type after the cache served it")
        #expect(controller.canRotateFromMenu)
        #expect(!controller.showsRotateUnavailableReason, "a PNG is not told it cannot be rotated")
    }

    /// The same after 保存副本: the copy is written, b.png shows and takes a rotation.
    @Test(.timeLimit(.minutes(3))) func issue1065Fix2SaveCopyReleasesEdits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        controller.editedCopyFeedback = { _ in }
        try context.perform("viewer.rotate-left.menu")
        try context.arrow(issue1065RightArrow)
        try #require(context.alerts.count == 1)
        context.answerAlert(.save)
        try await waitUntil("b.png shown after the copy", timeout: .seconds(60)) {
            issue1065Showing(context, context.second) && controller.session.imageStatus == .showing
                && controller.editedCopyTask == nil
        }
        try await context.settle()
        #expect(context.exists("a-edited.png"))
        try expectEditsReleased(context, "on b.png after 保存副本")
        try expectRotationLands(context, "on b.png after 保存副本")
    }

    /// 取消 keeps a.png with its edit, and the next edit lands at once.
    @Test(.timeLimit(.minutes(3))) func issue1065Fix2CancelReleasesEdits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        try context.perform("viewer.rotate-left.menu")
        try context.arrow(issue1065RightArrow)
        try #require(context.alerts.count == 1)
        context.answerAlert(.cancel)
        try await context.settle()
        #expect(issue1065Showing(context, context.first))
        try expectEditsReleased(context, "on a.png after 取消")
        try expectRotationLands(context, "on a.png after 取消")
    }
}
