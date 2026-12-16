import AppKit
import Testing
import MadoApplication
import MadoCore

private let issue1066Body = "Save an edited copy or discard your changes. The original file stays unchanged."
private let issue1066Sentence = "Unsaved edits are not restored when you reopen Mado."

/// #1066 WI-9 (P5-07, EDIT-06): quitting, logging out or restarting with one dirty window shows that window's alert
/// plus one sentence saying unsaved edits are not restored; the help site says Mado does not recover them.
@MainActor @Suite(.serialized) struct Issue1066QuitSentenceAppTests {
    @Test(.timeLimit(.minutes(1))) func issue1066QuitAddsTheNotRestoredSentence() throws {
        let quit = EditDepartureAlert.make(EditDeparturePrompt(fileName: "a.png", reason: .quitApp)) { $0 }
        #expect(quit.informativeText == issue1066Body + " " + issue1066Sentence)
        #expect(quit.messageText == "Save changes to ‘a.png’?")
        let zh: (String) -> String = { (try? issue690CatalogValue($0, "zh-Hans")) ?? "missing \($0)" }
        let quitZH = EditDepartureAlert.make(EditDeparturePrompt(fileName: "a.png", reason: .quitApp), localize: zh)
        #expect(quitZH.informativeText == "可以保存副本或放弃更改。原文件保持不变。再次打开 Mado 时，未保存的编辑不会恢复。")
        for reason in [AnnotateLeaveReason.changeImage, .closeWindow, .escape] {
            let other = EditDepartureAlert.make(EditDeparturePrompt(fileName: "a.png", reason: reason)) { $0 }
            #expect(other.informativeText == issue1066Body, "only quitting adds the sentence (\(reason))")
        }
    }

    /// The window's own alert on ⌘Q carries the sentence.
    @Test(.timeLimit(.minutes(3))) func issue1066WindowQuitAlertSaysNotRestored() async throws {
        let context = try await Issue690Context()
        defer { context.close() }
        let controller = try await context.open(fakeUI: false)
        controller.rotate(.right, actionName: "Rotate Right")
        #expect(context.quit.shouldTerminate() == .terminateLater)
        let alert = try #require(context.alerts.last?.alert)
        #expect(alert.informativeText.hasSuffix(issue1066Sentence))
        context.answerAlert(.cancel)
        #expect(context.replies == [false])
    }

    @Test(.timeLimit(.minutes(1))) func issue1066HelpSaysNoRecovery() throws {
        let site = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("site/index.html")
        let html = try String(contentsOf: site, encoding: .utf8)
        #expect(html.contains("Mado 不会在崩溃或退出后恢复未保存的编辑。"))
        #expect(html.contains("Mado does not recover unsaved edits after a crash or quit."))
    }
}
