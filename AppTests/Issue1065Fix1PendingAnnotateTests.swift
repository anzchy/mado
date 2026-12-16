import AppKit
import Testing
import MadoApplication
import MadoCore

/// A window whose only change is still pending (typed text, a drawn crop) until it is committed.
@MainActor private final class Issue1065PendingParticipant: EditQuitParticipant {
    var pending = true
    var committed = 0
    var asked = 0
    var hasUnsavedEdits: Bool { committed > 0 }
    func commitPendingEdits() { committed += 1 }
    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void) { asked += 1 }
}

private let issue1065PageSize = CGSize(width: 1600, height: 2400)

/// #1065 fix round 1, findings 2 and 7 (P5-07, EDIT-06, EDIT-07): typed text and a drawn crop are committed before
/// anything decides whether the window has unsaved edits, as closing the window and changing images already did.
@MainActor @Suite(.serialized) struct Issue1065Fix1PendingAnnotateTests {
    /// Pure: the quit asks every participant to commit its pending work before it filters the dirty ones.
    @Test(.timeLimit(.minutes(1))) func issue1065FixQuitCommitsPendingWorkBeforeChoosing() {
        let window = Issue1065PendingParticipant()
        let quit = EditQuitController { [window] }
        quit.reply = { _ in }
        #expect(quit.shouldTerminate() == .terminateLater)
        #expect(window.committed == 1 && window.asked == 1)
    }

    /// ⌘Q with only typed, uncommitted text asks through the window's own alert.
    @Test(.timeLimit(.minutes(3))) func issue1065FixQuitAsksForUncommittedText() async throws {
        let context = try await Issue690Context(size: issue1065PageSize)
        defer { context.close() }
        let controller = try await context.open()
        controller.enterAnnotateMode()
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 600, y: 400))
        try context.type("Hi")
        #expect(try context.overlay().isEditingText)
        #expect(context.quit.shouldTerminate() == .terminateLater)
        #expect(context.ui.prompts.map(\.reason) == [.quitApp])
        #expect(controller.session.annotateMode?.document.marks.first?.text == "Hi")
        context.ui.pending?(.cancel)
        #expect(context.replies == [false])
        #expect(controller.session.isAnnotating)
    }

    /// ⌘Q with only a drawn, unapplied crop asks.
    @Test(.timeLimit(.minutes(3))) func issue1065FixQuitAsksForAnUnappliedCrop() async throws {
        let context = try await Issue690Context(size: issue1065PageSize)
        defer { context.close() }
        let controller = try await context.open()
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        try #require(controller.session.annotateMode?.pendingCrop != nil)
        #expect(context.quit.shouldTerminate() == .terminateLater)
        #expect(context.ui.prompts.map(\.reason) == [.quitApp])
        context.ui.pending?(.cancel)
        #expect(context.replies == [false])
    }

    /// An unsaved rotation and typed text: one alert, and 不保存 leaves without a second one.
    @Test(.timeLimit(.minutes(3))) func issue1065FixRotationAndTypedTextAskOnce() async throws {
        let context = try await Issue690Context(size: issue1065PageSize)
        defer { context.close() }
        let controller = try await context.open()
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        try context.key("t", code: 17)
        try context.click(CGPoint(x: 600, y: 400))
        try context.type("Hi")
        context.ui.answer = .discard
        controller.openInput([context.second])
        try await waitUntil("b.png shown", timeout: .seconds(60)) {
            controller.session.imageStatus == .showing && issue1065Showing(context, context.second)
        }
        #expect(context.ui.prompts.count == 1, "one alert for the rotation and the text")
        #expect(!controller.session.isAnnotating)
    }

    /// The same with a drawn crop and the close button: one alert; 取消 keeps everything.
    @Test(.timeLimit(.minutes(3))) func issue1065FixRotationAndCropAskOnceOnClose() async throws {
        let context = try await Issue690Context(size: issue1065PageSize)
        defer { context.close() }
        let controller = try await context.open()
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        try context.key("c", code: 8)
        try context.drag(from: CGPoint(x: 400, y: 200), to: CGPoint(x: 500, y: 300))
        context.ui.answer = .cancel
        #expect(!controller.windowShouldClose(window))
        try await context.settle()
        #expect(context.ui.prompts.count == 1)
        #expect(controller.session.isAnnotating)
        #expect(controller.session.annotateMode?.document.crop != nil, "the drawn crop is kept as applied")
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    }
}
