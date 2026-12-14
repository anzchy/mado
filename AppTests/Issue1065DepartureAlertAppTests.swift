import AppKit
import Testing
import MadoApplication
import MadoCore

/// #1065 WI-3 (P5-07, EDIT-06): one native alert asks before unsaved edits are left. Owner wording 2026-12-10:
/// 要保存对“%@”的编辑吗？ / 可以保存副本或放弃更改。原文件保持不变。 / 保存副本 (Return) · 不保存 (⌘D) · 取消 (Esc).
@MainActor @Suite(.serialized) struct Issue1065DepartureAlertAppTests {
    @Test(.timeLimit(.minutes(1))) func issue1065AlertWordingAndKeys() throws {
        let prompt = EditDeparturePrompt(fileName: "DSC_0342.jpg", reason: .escape)
        let english = EditDepartureAlert.make(prompt) { $0 }
        #expect(english.messageText == "Save changes to ‘DSC_0342.jpg’?")
        #expect(english.informativeText == "Save an edited copy or discard your changes. The original file stays unchanged.")
        #expect(english.buttons.map(\.title) == ["Save Copy", "Don't Save", "Cancel"])
        let chinese = EditDepartureAlert.make(prompt) { (try? issue690CatalogValue($0, "zh-Hans")) ?? "missing \($0)" }
        #expect(chinese.messageText == "要保存对“DSC_0342.jpg”的编辑吗？")
        #expect(chinese.informativeText == "可以保存副本或放弃更改。原文件保持不变。")
        #expect(chinese.buttons.map(\.title) == ["保存副本", "不保存", "取消"])
        for alert in [english, chinese] {
            let buttons = alert.buttons
            try #require(buttons.count == 3)
            #expect(buttons[0].keyEquivalent == "\r", "保存副本 is the default button")
            #expect(buttons[1].keyEquivalent == "d" && buttons[1].keyEquivalentModifierMask == .command)
            #expect(buttons[2].keyEquivalent == "\u{1b}", "Esc (and ⌘.) is 取消 in every language")
        }
        #expect(EditDepartureAlert.choice(for: .alertFirstButtonReturn) == .save)
        #expect(EditDepartureAlert.choice(for: .alertSecondButtonReturn) == .discard)
        #expect(EditDepartureAlert.choice(for: .alertThirdButtonReturn) == .cancel)
        #expect(EditDepartureAlert.choice(for: .cancel) == .cancel)
    }

    /// Annotate Mode's Esc asks through the shared alert (no page-39 sheet); while it is up keys and menus do nothing;
    /// each answer does what it says, and leaving Annotate Mode keeps the viewer's unsaved rotation.
    @Test(.timeLimit(.minutes(3))) func issue1065AnnotateEscAsksThroughTheSharedAlert() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        let window = try #require(controller.window)
        controller.rotate(.right, actionName: "Rotate Right")
        controller.enterAnnotateMode()
        context.mark()
        try context.key("v", code: 9)
        #expect(controller.session.annotateMode?.tool == .select)
        try context.key("\u{1b}", code: 53)
        try #require(context.alerts.count == 1)
        #expect(context.alerts[0].alert.messageText.contains("a.png"))
        #expect(context.alerts[0].alert.buttons.count == 3)
        #expect(controller.editState.prompting)
        try context.key("r", code: 15)
        #expect(controller.session.annotateMode?.tool == .select, "keys wait for the answer")
        #expect(try !context.enabled("annotate.save.menu"))
        context.answerAlert(.cancel)
        #expect(!controller.editState.prompting)
        #expect(controller.session.isAnnotating && controller.session.annotateMode?.document.marks.count == 1)
        try context.key("\u{1b}", code: 53)
        try #require(context.alerts.count == 2)
        context.answerAlert(.discard)
        #expect(!controller.session.isAnnotating)
        #expect(try context.names() == ["a.png", "b.png"])
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1),
                "leaving Annotate Mode keeps the viewer's rotation")
        #expect(controller.editState.session?.unsavedParts == [.recipe])
        #expect(window.isDocumentEdited)
        controller.enterAnnotateMode()
        context.mark()
        try context.key("\u{1b}", code: 53)
        try #require(context.alerts.count == 3)
        context.answerAlert(.save)
        try await waitUntil("saved, then left", timeout: .seconds(60)) { !controller.session.isAnnotating }
        #expect(context.exists("a-annotated.png"))
        #expect(controller.session.editRecipe.orientation == Orientation(quarterTurns: 1))
    }
}
