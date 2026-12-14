import AppKit
import Testing
import MadoApplication
import MadoCore

/// A window that answers its quit review when the test says so.
@MainActor private final class Issue1066Participant: EditQuitParticipant {
    var hasUnsavedEdits: Bool
    var asked = 0
    var pending: (@MainActor (EditQuitWindowOutcome) -> Void)?
    init(dirty: Bool) { hasUnsavedEdits = dirty }
    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void) {
        asked += 1
        pending = finished
    }
}

/// A Save Copy whose encoder always fails.
private struct Issue1066FailingEngine: ExportEngine {
    func inspect(source: URL, recipe: EditRecipe) throws -> ExportInspection {
        .init(defaultFormat: .png, originalDimensions: .init(width: 4, height: 2))
    }
    func estimateBytes(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> Int { 1 }
    func encode(source: URL, recipe: EditRecipe, options: ExportOptions) throws -> EncodedExport {
        throw ExportEngineError.encodeFailed
    }
}

/// Records the summary alerts and the late replies of one quit controller.
@MainActor private final class Issue1066Quit {
    let controller: EditQuitController
    var summaries: [(alert: NSAlert, answer: @MainActor (NSApplication.ModalResponse) -> Void)] = []
    var replies: [Bool] = []
    init(_ participants: @escaping @MainActor () -> [any EditQuitParticipant]) {
        controller = EditQuitController(participants: participants)
        controller.runSummary = { [unowned self] alert, answer in summaries.append((alert, answer)) }
        controller.reply = { [unowned self] in replies.append($0) }
    }
}

/// #1066 WI-8 (P5-07, EDIT-06): ⌘Q, logout and restart ask once per quit. One dirty window shows its own alert; two
/// or more show the summary 「有 N 个窗口存在未保存的编辑」 with 审查更改… · 全部放弃 · 取消.
@MainActor @Suite(.serialized) struct Issue1066QuitAppTests {
    @Test(.timeLimit(.minutes(1))) func issue1066SummaryWordingAndKeys() throws {
        let english = EditQuitSummaryAlert.make(count: 2) { $0 }
        #expect(english.messageText == "2 windows have unsaved edits")
        #expect(english.informativeText == "You haven't saved copies of these edits. Unsaved edits are not restored when "
                + "you reopen Mado. The originals are not changed.")
        #expect(english.buttons.map(\.title) == ["Review Changes…", "Discard All", "Cancel"])
        let chinese = EditQuitSummaryAlert.make(count: 3) { (try? issue690CatalogValue($0, "zh-Hans")) ?? "missing \($0)" }
        #expect(chinese.messageText == "有 3 个窗口存在未保存的编辑")
        #expect(chinese.informativeText == "你还没有保存这些编辑的副本。再次打开 Mado 时，未保存的编辑不会恢复。原图不会被改动。")
        #expect(chinese.buttons.map(\.title) == ["审查更改…", "全部放弃", "取消"])
        for alert in [english, chinese] {
            let buttons = alert.buttons
            try #require(buttons.count == 3)
            #expect(buttons[0].keyEquivalent == "\r")
            #expect(buttons[1].keyEquivalent == "d" && buttons[1].keyEquivalentModifierMask == .command)
            #expect(buttons[2].keyEquivalent == "\u{1b}")
        }
        #expect(EditQuitSummaryAlert.choice(for: .alertFirstButtonReturn) == .reviewChanges)
        #expect(EditQuitSummaryAlert.choice(for: .alertSecondButtonReturn) == .discardAll)
        #expect(EditQuitSummaryAlert.choice(for: .alertThirdButtonReturn) == .cancel)
    }

    /// 审查更改… asks each dirty window in turn (clean ones never); 取消 in the middle stops the quit and the rest
    /// is never asked.
    @Test(.timeLimit(.minutes(1))) func issue1066ReviewInOrderAndCancelStops() throws {
        let a = Issue1066Participant(dirty: true), b = Issue1066Participant(dirty: false)
        let c = Issue1066Participant(dirty: true), d = Issue1066Participant(dirty: true)
        let quit = Issue1066Quit { [a, b, c, d] }
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        try #require(quit.summaries.count == 1)
        #expect(quit.summaries[0].alert.messageText.contains("3"))
        quit.summaries[0].answer(.alertFirstButtonReturn)
        #expect(a.asked == 1 && c.asked == 0)
        a.pending?(.saved)
        #expect(c.asked == 1)
        c.pending?(.cancelled)
        #expect(quit.replies == [false])
        #expect(b.asked == 0 && d.asked == 0)
        // A new quit starts over.
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        #expect(quit.summaries.count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func issue1066DiscardAllAndCancelOnTheSummary() throws {
        let a = Issue1066Participant(dirty: true), b = Issue1066Participant(dirty: true)
        let quit = Issue1066Quit { [a, b] }
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        try #require(quit.summaries.count == 1)
        quit.summaries[0].answer(.alertSecondButtonReturn)
        #expect(quit.replies == [true])
        #expect(a.asked == 0 && b.asked == 0, "全部放弃 asks no window")
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        try #require(quit.summaries.count == 2)
        quit.summaries[1].answer(.alertThirdButtonReturn)
        #expect(quit.replies == [true, false])
    }

    /// One dirty window: its own alert at once, no summary; a failed save stops the quit. Nothing dirty quits now.
    @Test(.timeLimit(.minutes(1))) func issue1066OneDirtyWindowAndNone() {
        let a = Issue1066Participant(dirty: true), clean = Issue1066Participant(dirty: false)
        let quit = Issue1066Quit { [clean, a] }
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        #expect(quit.summaries.isEmpty && a.asked == 1)
        a.pending?(.saveFailed)
        #expect(quit.replies == [false])
        a.hasUnsavedEdits = false
        #expect(quit.controller.shouldTerminate() == .terminateNow)
        #expect(Issue1066Quit { [] }.controller.shouldTerminate() == .terminateNow)
    }

    /// The real window: its own departure alert with the quit reason; 保存副本 writes the copy, then the app quits.
    @Test(.timeLimit(.minutes(3))) func issue1066WindowSavesThenQuits() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        let quit = Issue1066Quit { [controller] }
        #expect(quit.controller.shouldTerminate() == .terminateNow, "a clean window quits at once")
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .save
        try #require(quit.controller.shouldTerminate() == .terminateLater)
        #expect(context.ui.prompts == [EditDeparturePrompt(fileName: "a.png", reason: .quitApp)])
        try await waitUntil("saved, then quit", timeout: .seconds(60)) { quit.replies == [true] }
        #expect(context.exists("a-edited.png"))
    }

    @Test(.timeLimit(.minutes(3))) func issue1066WindowSaveFailureStopsTheQuit() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        controller.editedCopyFeedback = { _ in }
        controller.editedCopyEngine = Issue1066FailingEngine()
        let quit = Issue1066Quit { [controller] }
        controller.rotate(.right, actionName: "Rotate Right")
        context.ui.answer = .save
        try #require(quit.controller.shouldTerminate() == .terminateLater)
        try await waitUntil("the quit stopped", timeout: .seconds(60)) { quit.replies == [false] }
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
        #expect(controller.editSessionSnapshot?.isDirty == true)
    }

    /// 不保存 during a quit discards nothing until the app ends: when a later window cancels, the edits are all
    /// still there.
    @Test(.timeLimit(.minutes(3))) func issue1066DiscardWaitsForTheQuit() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let other = Issue1066Participant(dirty: true)
        let quit = Issue1066Quit { [controller, other] }
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        context.mark()
        context.ui.answer = .discard
        #expect(quit.controller.shouldTerminate() == .terminateLater)
        quit.summaries.first?.answer(.alertFirstButtonReturn)
        #expect(context.ui.prompts.count == 1)
        #expect(other.asked == 1)
        other.pending?(.cancelled)
        #expect(quit.replies == [false])
        #expect(controller.session.isAnnotating && controller.session.annotateMode?.document.marks.count == 1)
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    }

    /// ⌘Q while a departure is already asking: no second alert, and the quit stops.
    @Test(.timeLimit(.minutes(3))) func issue1066QuitWhileADepartureIsPending() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open()
        let quit = Issue1066Quit { [controller] }
        controller.rotate(.right, actionName: "Rotate Right")
        controller.openInput([context.second])
        #expect(context.ui.prompts.count == 1)
        #expect(quit.controller.shouldTerminate() == .terminateCancel)
        #expect(context.ui.prompts.count == 1, "never two prompts")
    }
}
