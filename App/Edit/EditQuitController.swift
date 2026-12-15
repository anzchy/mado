import AppKit
import MadoApplication
import OSLog

/// A window that may hold unsaved edits when the app quits (#1066). Production has 0 or 1; tests inject more.
@MainActor protocol EditQuitParticipant: AnyObject {
    var hasUnsavedEdits: Bool { get }
    /// Turns work still in progress (typed text, a drawn crop) into edits before the quit asks who is dirty.
    func commitPendingEdits()
    /// Shows this window's own departure alert for quitting; `finished` reports how it ended.
    func reviewForQuit(_ finished: @escaping @MainActor (EditQuitWindowOutcome) -> Void)
}

extension EditQuitParticipant {
    func commitPendingEdits() {}
}

/// The summary alert for two or more dirty windows (zh and English wording owner-confirmed, 2026-12-13, #1066).
/// It only shows for two or more windows, so the title needs no singular form.
enum EditQuitSummaryAlert {
    static func make(count: Int, localize: (String) -> String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(format: localize("%lld windows have unsaved edits"), count)
        alert.informativeText = localize("You haven't saved copies of these edits. Unsaved edits are not restored when "
            + "you reopen Mado. The originals are not changed.")
        let review = alert.addButton(withTitle: localize("Review Changes…"))
        let discard = alert.addButton(withTitle: localize("Discard All"))
        let cancel = alert.addButton(withTitle: localize("Cancel"))
        review.keyEquivalent = "\r"
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        // As in the departure alert: 取消 gets Esc (and so ⌘.) in every language.
        cancel.keyEquivalent = "\u{1b}"
        cancel.keyEquivalentModifierMask = []
        return alert
    }

    static func choice(for response: NSApplication.ModalResponse) -> EditQuitSummaryChoice {
        switch response {
        case .alertFirstButtonReturn: .reviewChanges
        case .alertSecondButtonReturn: .discardAll
        default: .cancel
        }
    }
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

    private struct Weak { weak var value: (any EditQuitParticipant)? }
    private var review: EditQuitReview<ObjectIdentifier>?
    private var windows: [ObjectIdentifier: Weak] = [:]
    private var answer: (@MainActor (Bool) -> Void)?

    init(participants: @escaping @MainActor () -> [any EditQuitParticipant]) { self.participants = participants }

    /// `applicationShouldTerminate`: quits now when nothing is unsaved, otherwise asks; a quit already asking is
    /// refused rather than asked twice.
    func shouldTerminate() -> NSApplication.TerminateReply {
        guard review == nil else {
            editDepartureLogger.info("quit refused: a quit is already asking")
            return .terminateCancel
        }
        let all = participants()
        // Typed text and a drawn crop count as edits, as they do on close and on an image change (#1065 fix1).
        all.forEach { $0.commitPendingEdits() }
        let dirty = all.filter(\.hasUnsavedEdits)
        editDepartureLogger.info("quit: \(dirty.count, privacy: .public) of \(all.count, privacy: .public) windows unsaved")
        windows = Dictionary(uniqueKeysWithValues: dirty.map { (ObjectIdentifier($0), Weak(value: $0)) })
        review = EditQuitReview(dirty: dirty.map { ObjectIdentifier($0) })
        let sync = AnnotateSyncAnswer()
        answer = { [weak self] quit in
            if sync.waiting { sync.value = quit } else { self?.reply(quit) }
        }
        perform(review?.start() ?? .terminate)
        sync.waiting = false
        switch sync.value {
        case true?: return .terminateNow
        case false?: return .terminateCancel
        case nil: return .terminateLater
        }
    }

    private func perform(_ action: EditQuitAction<ObjectIdentifier>) {
        switch action {
        case .terminate: end(quit: true)
        case .cancelQuit: end(quit: false)
        case .ignored: break
        case .showSummary(let count):
            runSummary(EditQuitSummaryAlert.make(count: count, localize: EditDepartureAlert.localized)) { [weak self] in
                guard let self, self.review != nil else { return }
                self.perform(self.review!.answerSummary(EditQuitSummaryAlert.choice(for: $0)))
            }
        case .review(let id):
            // A window closed meanwhile took its edits with it.
            guard let window = windows[id]?.value else { perform(review!.answerWindow(id, .discarded)); return }
            window.reviewForQuit { [weak self] outcome in
                guard let self, self.review != nil else { return }
                self.perform(self.review!.answerWindow(id, outcome))
            }
        }
    }

    private func end(quit: Bool) {
        if !quit { editDepartureLogger.info("quit refused: cancelled or a save failed") }
        let answer = answer
        review = nil
        windows = [:]
        self.answer = nil
        answer?(quit)
    }
}
