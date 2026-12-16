import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoMacUI

private let issue1065LeftArrow = String(UnicodeScalar(NSLeftArrowFunctionKey)!)

/// #1065 fix round 1, finding 9 (P5-07, EDIT-06, #1066): the lifecycle matrix rows that had no discriminating App test.
/// These are characterization tests: they pass on the fix round's code, which already behaves this way, and fail on
/// the mutations named in each test (listed in the handoff).
@MainActor @Suite(.serialized) struct Issue1065Fix1LifecycleTests {
    /// A cancelled save panel (no writable folder) ends the departure: the image, the edits and the undo stay, nothing
    /// is pending, and the next departure asks again.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleSavePanelCancelEndsTheDeparture() async throws {
        let context = try await Issue690Context(grant: false)
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        var panels = 0
        controller.editedCopyPanel = { _, _, _, _ in
            panels += 1
            return nil
        }
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .save
        controller.openInput([context.second])
        try await waitUntil("the panel was cancelled", timeout: .seconds(60)) {
            panels == 1 && controller.editedCopyTask == nil && !controller.editState.departing
        }
        try await context.settle()
        #expect(issue1065Showing(context, context.first))
        #expect(controller.editState.departureSave == nil)
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
        #expect(controller.editSessionSnapshot?.isDirty == true)
        #expect(try context.names() == ["a.png", "b.png"])
        context.ui.answer = .cancel
        controller.openInput([context.second])
        #expect(context.ui.prompts.count == 2, "asked again")
    }

    /// A folder change seen by the watcher while the alert is up neither navigates nor dismisses the alert.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleFolderRefreshWhileAskingChangesNothing() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        try context.arrow(issue1065RightArrow)
        try #require(context.ui.prompts.count == 1)
        try Data(contentsOf: context.first).write(to: context.folder.appendingPathComponent("c.png"))
        try await waitUntil("the watcher saw c.png", timeout: .seconds(30)) {
            controller.session.folderScan?.sourceSnapshot?.entries.contains { $0.url.lastPathComponent == "c.png" } == true
        }
        try await context.settle()
        #expect(context.ui.prompts.count == 1)
        #expect(context.ui.pending != nil, "the alert is still up")
        #expect(issue1065Showing(context, context.first))
        context.ui.pending?(.cancel)
        try await context.settle()
        #expect(issue1065Showing(context, context.first))
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
        #expect(controller.editSessionSnapshot?.isDirty == true)
    }

    /// Export writes a copy but is not a Save Copy: the edited dot stays and leaving still asks.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleExportKeepsTheDot() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        window.makeKeyAndOrderFront(nil)
        controller.rotate(.right, actionName: "Rotate Right")
        try await waitUntil("edited dot after a rotation", timeout: .seconds(10)) { window.isDocumentEdited }
        let target = context.folder.appendingPathComponent("exported.png")
        controller.exportFlowOverride = ViewerExportFlow(window: window, leases: context.services.files,
            destination: { source, _, _ in
                let binding = ExportSavePanelBinding(source: source)
                binding.filename(target.lastPathComponent, confirmed: true, displayedURL: target)
                try binding.validate(target)
                return try binding.complete(response: .OK, selectedURL: target)
            })
        controller.exportFeedback = { _ in }
        controller.requestExport()
        try await waitUntil("export options", timeout: .seconds(60)) { controller.activeExportSheet != nil }
        controller.activeExportSheet?.submit()
        try await waitUntil("exported", timeout: .seconds(60)) {
            FileManager.default.fileExists(atPath: target.path) && controller.canExportFromMenu
        }
        #expect(window.isDocumentEdited, "Export does not clear the edited dot")
        #expect(controller.editSessionSnapshot?.isDirty == true)
        #expect(controller.hasUnsavedEdits)
    }

    /// The sidebar's folder row asks once while dirty; 取消 stays.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleSidebarFolderSelectAsks() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let shell = try #require(context.views(GridShellView.self).first)
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .cancel
        shell.onSelectFolder?(context.folder)
        #expect(context.ui.prompts == [EditDeparturePrompt(fileName: "a.png", reason: .changeImage)])
        try await context.settle()
        #expect(issue1065Showing(context, context.first))
        #expect(controller.session.mode == .viewing)
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    }

    /// 取消 keeps the zoom, the selection, the focus and the first responder as they were.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleCancelKeepsZoomSelectionAndFocus() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        let router = CommandRouter(implementedCommands: Set(CommandID.allCases))
        #expect(router.route(.zoomIn, from: .menu, to: controller.session))
        try await context.settle()
        let zoom = controller.session.zoomMode, image = try context.imageRect()
        let selection = controller.session.selection, focus = controller.session.inspectorFocus.focus
        let responder = window.firstResponder
        context.ui.answer = .cancel
        try context.arrow(issue1065RightArrow)
        try await context.settle()
        #expect(context.ui.prompts.count == 1)
        #expect(controller.session.zoomMode == zoom)
        try context.expectImage(image, "the zoomed image did not move")
        #expect(controller.session.selection == selection)
        #expect(controller.session.inspectorFocus.focus == focus)
        #expect(window.firstResponder === responder)
    }

    /// ⌘Q while a departure's 保存副本 is still writing: no second alert, the quit stops, and the departure finishes.
    @Test(.timeLimit(.minutes(3))) func issue1066LifecycleQuitDuringADepartureSave() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, url in
            if step == .leaseAcquire, url.lastPathComponent == "a-edited.png" { await hold.wait() }
        }
        try context.arrow(issue1065RightArrow)
        context.ui.pending?(.save)
        try await waitUntil("departure save held", timeout: .seconds(30)) { await hold.entered }
        #expect(context.quit.shouldTerminate() == .terminateCancel)
        #expect(context.ui.prompts.count == 1, "never two prompts")
        await hold.release()
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
        }
        #expect(context.exists("a-edited.png"))
    }

    /// ← asks like →, naming the image being left.
    @Test(.timeLimit(.minutes(3))) func issue1065LifecycleLeftArrowAsks() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        try context.arrow(issue1065RightArrow)
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
        }
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .discard
        try context.arrow(issue1065LeftArrow)
        #expect(context.ui.prompts == [EditDeparturePrompt(fileName: "b.png", reason: .changeImage)])
        try await waitUntil("a.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.first)
        }
        #expect(controller.session.editRecipe.isIdentity)
    }
}
