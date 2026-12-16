import AppKit
import Testing
import MadoApplication
import MadoCore
import MadoInfrastructure

/// #1065 fix round 1, findings 3 and 6 (P5-07, EDIT-06, #1066): a departure's 保存副本 never depends on a ⌘S Save
/// Copy that is still running. It waits for that save, then goes on; the quit is always answered.
@MainActor @Suite(.serialized) struct Issue1065Fix1InFlightSaveTests {
    /// A rotated, ⌘S (held), 不保存 to B, B edited, ⌘Q, 保存副本: once A's copy is written, B's is too and the app quits.
    @Test(.timeLimit(.minutes(3))) func issue1065FixQuitAfterAnEarlierImagesSaveIsAnswered() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, url in
            if step == .leaseAcquire, url.lastPathComponent == "a-edited.png" { await hold.wait() }
        }
        controller.requestSaveEditedCopy()
        try await waitUntil("a's copy held", timeout: .seconds(30)) { await hold.entered }
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
        }
        // B is edited while A's copy is still being written.
        controller.session.rotate(.right, undoManager: controller.window?.undoManager, actionName: "Rotate Right")
        #expect(controller.editSessionSnapshot?.isDirty == true)
        context.ui.answer = .save
        #expect(context.quit.shouldTerminate() == .terminateLater)
        #expect(context.ui.prompts.last == EditDeparturePrompt(fileName: "b.png", reason: .quitApp))
        await hold.release()
        try await waitUntil("the quit is answered", timeout: .seconds(20)) { !context.replies.isEmpty }
        #expect(context.replies == [true])
        #expect(context.exists("a-edited.png") && context.exists("b-edited.png"))
    }

    /// ⌘S still writing this image's copy when 保存副本 is chosen: the departure waits for it and leaves once it is
    /// written; no second copy, and never a silent stop.
    @Test(.timeLimit(.minutes(3))) func issue1065FixSaveCopyWaitsForThisImagesSave() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.rotate(.right, actionName: "Rotate Right")
        let hold = Issue1065Hold()
        controller.editedCopyWriterHook = { step, url in
            if step == .leaseAcquire, url.lastPathComponent == "a-edited.png" { await hold.wait() }
        }
        controller.requestSaveEditedCopy()
        try await waitUntil("a's copy held", timeout: .seconds(30)) { await hold.entered }
        try context.arrow(issue1065RightArrow)
        try #require(context.ui.prompts.count == 1)
        context.ui.pending?(.save)
        try await context.settle()
        await hold.release()
        try await waitUntil("b.png shown", timeout: .seconds(20)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
        }
        #expect(context.ui.prompts.count == 1)
        #expect(try context.names() == ["a-edited.png", "a.png", "b.png"], "one copy, written once")
    }
}
