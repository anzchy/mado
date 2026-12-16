import AppKit
import Testing
import MadoApplication
import MadoCore

/// A Save Copy whose encoder always fails (#1065: a failed save never leaves).
private struct Issue1065FailingEngine: ExportEngine {
    func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        .init(defaultFormat: .png, originalDimensions: .init(width: 4, height: 2))
    }
    func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int { 1 }
    func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        throw ExportEngineError.encodeFailed
    }
}

private let issue1065Turned = Orientation(quarterTurns: 1)
private let rightArrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)

/// The shown file, compared by resolved path: ←/→ load from the folder scan's `/private/var` spelling.
@MainActor private func issue1065Shows(_ context: Issue690Context, _ url: URL) -> Bool {
    context.controller.session.imageLoader.fileURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath()
}

@MainActor private func issue1065ShowsSecond(_ context: Issue690Context) async throws {
    try await waitUntil("b.png shown", timeout: .seconds(60)) {
        context.controller.session.imageStatus == .showing && issue1065Shows(context, context.second)
    }
}

/// #1065 WI-4 (P5-07, EDIT-06): every path that leaves the shown image or closes the window asks once while the Edit
/// Session is dirty and never while it is clean; 取消 keeps everything, 不保存 leaves, 保存副本 leaves only after that
/// save succeeded.
@MainActor @Suite(.serialized) struct Issue1065DepartureGuardAppTests {
    @Test(.timeLimit(.minutes(3))) func issue1065NextAsksOnceAndCancelKeepsEverything() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        try context.arrow(rightArrow)
        #expect(context.ui.prompts == [EditDeparturePrompt(fileName: "a.png", reason: .changeImage)])
        // Key repeat while the alert is up does nothing: no second alert, no navigation.
        try context.arrow(rightArrow)
        try context.arrow(rightArrow)
        try await context.settle()
        #expect(context.ui.prompts.count == 1)
        #expect(issue1065Shows(context, context.first))
        context.ui.pending?(.cancel)
        try await context.settle()
        #expect(issue1065Shows(context, context.first))
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
        #expect(window.isDocumentEdited)
        window.undoManager?.undo()
        #expect(controller.session.editRecipe.isIdentity, "取消 keeps the undo history")
        window.undoManager?.redo()
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
        // Asked again on the next attempt.
        try context.arrow(rightArrow)
        #expect(context.ui.prompts.count == 2)
    }

    @Test(.timeLimit(.minutes(3))) func issue1065DiscardLeavesAndCleanNeverAsks() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        // Four quarter turns are the original: no alert.
        for _ in 0..<4 { controller.rotate(.right, actionName: "Rotate Right") }
        try context.arrow(rightArrow)
        try await issue1065ShowsSecond(context)
        #expect(context.ui.prompts.isEmpty)
        controller.openInput([context.first])
        try await waitUntil("a.png again", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Shows(context, context.first)
        }
        #expect(context.ui.prompts.isEmpty)
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .discard
        try context.arrow(rightArrow)
        try await issue1065ShowsSecond(context)
        #expect(context.ui.prompts.count == 1)
        #expect(controller.session.editRecipe.isIdentity)
        #expect(controller.editSessionSnapshot?.isDirty == false)
        try await waitUntil("no dot after 不保存", timeout: .seconds(10)) { !window.isDocumentEdited }
        #expect(try context.names() == ["a.png", "b.png"], "不保存 writes nothing")
    }

    @Test(.timeLimit(.minutes(3))) func issue1065SaveCopyThenLeaves() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .save
        controller.openInput([context.second])
        try await issue1065ShowsSecond(context)
        #expect(context.exists("a-edited.png"))
        #expect(context.ui.prompts.count == 1)
        #expect(controller.editSessionSnapshot?.isDirty == false)
    }

    @Test(.timeLimit(.minutes(3))) func issue1065SaveFailureStaysWithTheEdits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        var feedback: [SaveEditedCopyResult] = []
        controller.editedCopyFeedback = { feedback.append($0) }
        controller.editedCopyEngine = Issue1065FailingEngine()
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .save
        try context.arrow(rightArrow)
        try await waitUntil("the save failed", timeout: .seconds(60)) { controller.editedCopyTask == nil && !feedback.isEmpty }
        try await context.settle()
        #expect(issue1065Shows(context, context.first))
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
        #expect(controller.editSessionSnapshot?.isDirty == true)
        #expect(try context.names() == ["a.png", "b.png"])
        // The failed departure is over: the next attempt asks again.
        context.ui.answer = .cancel
        try context.arrow(rightArrow)
        #expect(context.ui.prompts.count == 2)
    }

    /// Opening another image, a folder, a recent folder, ⌘O's folder, 返回网格 and closing the window each ask once.
    @Test(.timeLimit(.minutes(3))) func issue1065EveryPathAsksWhileDirty() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .cancel
        controller.openInput([context.second])
        #expect(context.ui.prompts.count == 1, "external Open reusing the window")
        controller.openGrantedFolder(context.folder)
        #expect(context.ui.prompts.count == 2, "⌘O's chosen folder")
        controller.openRecent(RecentFolder(rootID: AccessRootID(), url: context.folder, displayName: "Trip"))
        #expect(context.ui.prompts.count == 3, "a recent folder")
        if controller.session.canReturnToSource {
            controller.session.perform(intent: .returnToGrid)
            #expect(context.ui.prompts.count == 4, "返回网格")
        } else {
            Issue.record("a single image opened from its folder can return to it")
        }
        #expect(!controller.windowShouldClose(window), "the close button and ⌘W")
        #expect(context.ui.prompts.last == EditDeparturePrompt(fileName: "a.png", reason: .closeWindow))
        try await context.settle()
        #expect(issue1065Shows(context, context.first))
        #expect(controller.session.mode == .viewing)
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
        // The same image again is not a departure: no alert, no reload, the edit stays.
        controller.openInput([context.first])
        #expect(context.ui.prompts.count == 5)
        try await context.settle()
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
    }

    /// 保存副本 on the close button closes the window once the copy is written; a second departure while one is
    /// pending is ignored.
    @Test(.timeLimit(.minutes(3))) func issue1065CloseSavesThenClosesAndOneDepartureAtATime() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.editedCopyFeedback = { _ in }
        var closed = false
        let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                              queue: nil) { _ in MainActor.assumeIsolated { closed = true } }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(!controller.windowShouldClose(window))
        #expect(context.ui.prompts.count == 1)
        controller.openInput([context.second])
        try context.arrow(rightArrow)
        #expect(context.ui.prompts.count == 1, "one departure at a time")
        context.ui.pending?(.save)
        try await waitUntil("saved, then closed", timeout: .seconds(60)) { closed }
        #expect(context.exists("a-edited.png"))
        #expect(controller.session.imageLoader.fileURL?.lastPathComponent != "b.png", "the ignored Open never ran")
    }

    /// Unsaved marks and an unsaved rotation together: one alert. No single save writes both yet, so 保存副本 keeps
    /// everything and says why; 不保存 leaves.
    @Test(.timeLimit(.minutes(3))) func issue1065MarksAndRotationAskOnce() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        context.mark()
        #expect(controller.editState.session?.unsavedParts == [.recipe, .annotations])
        context.ui.answer = .save
        controller.openInput([context.second])
        #expect(context.ui.prompts.count == 1)
        try await context.settle()
        #expect(controller.session.isAnnotating && controller.session.annotateMode?.document.marks.count == 1)
        #expect(controller.session.editRecipe.orientation == issue1065Turned)
        #expect(issue1065Shows(context, context.first))
        #expect(context.alerts.count == 1, "the refusal says why")
        #expect(try context.names() == ["a.png", "b.png"])
        context.answerAlert(.cancel)
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await issue1065ShowsSecond(context)
        #expect(context.ui.prompts.count == 2, "one alert, not one per part")
        #expect(!controller.session.isAnnotating)
    }
}
