import AppKit
import MadoApplication

/// A window that may hold unsaved edits when the app quits (#1066). Production has 0 or 1; tests inject more.
@MainActor protocol EditQuitParticipant: AnyObject {
    var hasUnsavedEdits: Bool { get }
    /// Shows this window's own departure alert for quitting; `finished` reports how it ended.
    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void)
}

/// The summary alert for two or more dirty windows (zh wording confirmed 2026-12-13; English unconfirmed).
enum EditQuitSummaryAlert {
    static func make(count: Int, localize: (String) -> String) -> NSAlert { NSAlert() }

    static func choice(for response: NSApplication.ModalResponse) -> EditQuitSummaryChoice { .cancel }
}

/// ⌘Q, logout and restart over the participants (#1066): asks, then replies to the app once answered.
@MainActor final class EditQuitController {
    var participants: @MainActor () -> [any EditQuitParticipant]
    /// Runs the summary alert (tests answer it instead).
    var runSummary: @MainActor (NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = {
        alert, answer in answer(alert.runModal())
    }
    /// The late answer to `applicationShouldTerminate` after `.terminateLater`.
    var reply: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }

    init(participants: @escaping @MainActor () -> [any EditQuitParticipant]) { self.participants = participants }

    func shouldTerminate() -> NSApplication.TerminateReply { .terminateNow }
}
