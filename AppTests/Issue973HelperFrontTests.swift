import AppKit
import Testing
import MadoApplication

// #973 fix2 (device run v003-batch-1201, signed main 7e981d05): the give-back failed intermittently on a mouse
// Cancel, on Space, and on Retry → Cancel; Mado stayed in front. The capture helper ("Mado Capture Bar") is a
// separate process and is in front while the region is selected. Shown for Retry → Cancel (b7.fw.log: Capture Bar
// → Mado, then Capture Bar after Cancel, the previous app Chrome never seen again): the give-back went to the helper.
// Hypothesis, not shown, for the two failed mouse Cancels (their attempts left no front-app log): the same, the
// helper in front at host-up or its activation reported after. Not the cause of the Space failure (space-1 had no
// selection; the helper was never in front): see Issue973SpaceLateActivationTests. These tests drive the production
// note and the adapter's remember/watch factories with stand-in apps; Issue973HandOffFrontTests drives FrontApps
// over real NSWorkspace notifications.

final class App973: Sendable {
    let name: String
    init(_ name: String) { self.name = name }
}

@MainActor private func note973() -> FrontAppNote<App973> {
    FrontAppNote { app in
        switch app.name {
        case "Mado": .mado
        case "Mado Capture Bar": .captureHelper
        default: .other
        }
    }
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973Fix2TheNoteSkipsTheCaptureHelper() {
    let (warp, helper, mado, finder) = (App973("Warp"), App973("Mado Capture Bar"), App973("Mado"), App973("Finder"))
    let note = note973()
    #expect(note.noteAtHostUp(frontmost: helper) == nil, "nothing seen before the helper: nothing to give back")
    note.activated(warp)
    note.activated(helper)
    #expect(note.noteAtHostUp(frontmost: helper) === warp, "the helper in front: the app the user left for it")
    #expect(note.noteAtHostUp(frontmost: finder) === finder, "another app in front is noted as it is")
    #expect(note.noteAtHostUp(frontmost: mado) == nil, "the user was in Mado: Mado keeps the front")
    note.activated(mado)
    note.activated(helper)
    #expect(note.noteAtHostUp(frontmost: helper) == nil, "the user left Mado for the helper: nothing to give back")
    #expect(note.noteAtHostUp(frontmost: nil) == nil)
    #expect(!note.replacesNote(helper), "the helper's activation never replaces the note")
    #expect(!note.replacesNote(mado))
    #expect(note.replacesNote(finder))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973Fix2TheCaptureHelperIsKnownByItsBundleIdentifier() {
    #expect(FrontAppRole.of(bundleIdentifier: CaptureBarIdentity.bundleID, isCurrent: false) == .captureHelper)
    #expect(FrontAppRole.of(bundleIdentifier: "io.github.anzchy.mado", isCurrent: true) == .mado)
    #expect(FrontAppRole.of(bundleIdentifier: "dev.warp.Warp-Stable", isCurrent: false) == .other)
    #expect(FrontAppRole.of(bundleIdentifier: nil, isCurrent: false) == .other)
}

/// The #878 rig with the production remember/watch factories over stand-in apps.
@MainActor private final class Front973 {
    let note = note973()
    var frontmost: App973?
    var activate: (@MainActor (App973) -> Void)?
    let rig: Rig878Run

    init(_ rig: Rig878Run) {
        self.rig = rig
        rig.adapter.rememberFrontmostApp = ViewerRecogniseTableAdapter.remembering(note,
            frontmost: { [unowned self] in frontmost },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
        rig.adapter.watchFrontmostApps = ViewerRecogniseTableAdapter.watching(note,
            subscribe: { [unowned self] report in
                activate = report
                return { [unowned self] in activate = nil }
            },
            give: { [unowned rig] app in { rig.hostEvents.append("return \(app.name)") } })
    }

    /// An app becomes active: the always-on note sees it, and so does the host's watch while it is up.
    func becomesActive(_ app: App973) {
        note.activated(app)
        frontmost = app
        activate?(app)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973Fix2CancelWithTheHelperStillInFrontGivesTheFrontToThePreviousApp() async throws {
    // A click on Cancel of the cloud-off dialog if the request beat the helper's own exit (the hypothesis for
    // click-b / click-d): the host comes up with the helper in front.
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973(rig)
    front.becomesActive(App973("Warp"))
    front.becomesActive(App973("Mado Capture Bar"))
    try await rig.send(.setup)
    front.becomesActive(App973("Mado")) // the host's sheet takes the keyboard
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Warp"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973Fix2TheHelpersLateActivationDoesNotReplaceTheNote() async throws {
    // The helper's activation is reported after the host came up with Warp in front.
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973(rig)
    front.becomesActive(App973("Warp"))
    try await rig.send(.setup)
    front.becomesActive(App973("Mado Capture Bar"))
    front.becomesActive(App973("Mado"))
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show", "return Warp"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973Fix2RetryThenCancelGivesTheFrontToThePreviousApp() async throws {
    // b7: failure dialog over Chrome with the helper in front at host-up; a clicked Retry fronts Mado; Cancel on the
    // retried run's working sheet gives the front back to Chrome, once.
    let rig = Rig878Run()
    defer { rig.close() }
    let front = Front973(rig)
    let transport = RetryTransport973()
    let (settings, keys) = (rig.settings, rig.keys)
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: settings, credentials: keys, transport: transport, clipboard: clipboard,
                           recordConsent: { _ in }, report: { _ in }, onChange: onChange)
    }
    var cancelWorking: (@MainActor () -> Void)?
    rig.adapter.presentWorking = { _, _, onCancel in cancelWorking = onCancel }
    front.becomesActive(App973("Google Chrome"))
    front.becomesActive(App973("Mado Capture Bar"))
    try await rig.send(.image, image: try png878())
    let (alert, answer) = try #require(rig.failures.first)
    #expect(alert.buttons[1].title == "Retry")
    cancelWorking = nil
    front.becomesActive(App973("Mado")) // the click on Retry
    answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 1))
    for _ in 0..<300 where cancelWorking == nil { try await Task.sleep(for: .milliseconds(10)) }
    let cancel = try #require(cancelWorking, "the retried run shows the working sheet")
    cancel()
    try await rig.settle()
    #expect(rig.adapter.flow?.state == .cancelled)
    #expect(rig.hostEvents == ["show", "return Google Chrome"])
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973Fix2TheUserWasInMadoSoNothingIsGivenBack() async throws {
    // ⌃⌥5 from Mado's own viewer: the helper is in front at host-up, and the app before it was Mado.
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    let front = Front973(rig)
    front.becomesActive(App973("Mado"))
    front.becomesActive(App973("Mado Capture Bar"))
    try await rig.send(.setup)
    front.becomesActive(App973("Mado"))
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["show"])
}
