import AppKit
import Testing
import MadoApplication

// #973 (device run v003-batch-1130, residual of #967): with Mado in the background and another app in front, a mouse
// click on Cancel of the capture path's dialogs brought Mado and its viewer forward; Esc and Space did not. The host
// panel is non-activating, but the sheet AppKit puts on it is the alert's own panel, which does not prevent activation
// (`_preventsActivation` is 0 although its style mask carries `.nonactivatingPanel`), so the mouse-down on it activates
// Mado while key events do not. The cancel handler is the same for every input. A unit test cannot synthesise the
// window server's click activation, so these tests pin the remedy at the app seam: the app in front is noted before
// the host comes up, and every exit that neither shows a result nor opens Settings gives the front back to it (a
// no-op when nothing took it). A result still brings Mado forward (#967 fix1); Open Settings legitimately does too.

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973CancelOnTheSetupDialogGivesTheFrontBack() async throws {
    // ⌃⌥5 with Cloud Recognition off (the device repro c2-warm3/4).
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.setup)
    #expect(rig.hostEvents == ["remember", "show"], "the app in front is noted before the host comes up")
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["remember", "show", "return"])
    #expect(rig.activations == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973CancelOnTheThumbnailsCloudOffDialogGivesTheFrontBack() async throws {
    // The thumbnail's 识别表格 with Cloud Recognition off (the device repro c2-thumbB).
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.image, image: try png878())
    #expect(rig.adapter.flow?.state == .cloudOff)
    #expect(rig.hostEvents == ["remember", "show"])
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["remember", "show", "return"])
    #expect(rig.activations == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973DeclinedConsentAndAnsweredFailureGiveTheFrontBack() async throws {
    let declined = Rig878Run(consent: false)
    defer { declined.close() }
    try await declined.send(.image, image: try png878())
    declined.answerConsent?(false)
    try await declined.settle()
    #expect(declined.hostEvents == ["remember", "show", "return"])
    #expect(declined.activations == 0)

    // Every failure answer that leaves Mado (Cancel, Select Again) gives the front back once.
    let failed = Rig878Run(content: "no table")
    defer { failed.close() }
    try await failed.send(.image, image: try png878())
    let (alert, answer) = try #require(failed.failures.first)
    #expect(alert.buttons.last?.title == "Cancel")
    answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3))
    try await failed.settle()
    #expect(failed.hostEvents == ["remember", "show", "return"])
    try await failed.send(.image, image: try png878())
    try #require(failed.failures.count == 2)
    failed.failures[1].1(.alertFirstButtonReturn)
    try await failed.settle()
    #expect(failed.hostEvents == ["remember", "show", "return", "remember", "show", "return"])
    #expect(failed.activations == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973ResultAndOpenSettingsKeepMadoInFront() async throws {
    // A result brings Mado forward (#967 fix1) and does not give the front away.
    let result = Rig878Run()
    defer { result.close() }
    try await result.send(.image, image: try png878())
    #expect(result.adapter.panel != nil)
    #expect(result.activations == 1)
    #expect(!result.hostEvents.contains("return"))
    result.adapter.panel?.onClose()
    try await result.settle()
    #expect(!result.hostEvents.contains("return"), "closing the result panel later stays in Mado")

    // Open Settings fronts Settings on purpose; a Cancel on the waiting dialog then stays in Mado.
    let settings = Rig878Run(enabled: false)
    defer { settings.close() }
    try await settings.send(.setup)
    settings.answerGuide?(true)
    #expect(settings.opened == [.turnOnCloudRecognition])
    settings.answerGuide?(false)
    try await settings.settle()
    #expect(!settings.hostEvents.contains("return"))

    let thumbnail = Rig878Run(enabled: false)
    defer { thumbnail.close() }
    try await thumbnail.send(.image, image: try png878())
    thumbnail.answerGuide?(true)
    #expect(thumbnail.opened == [.turnOnCloudRecognition])
    thumbnail.answerGuide?(false)
    try await thumbnail.settle()
    #expect(!thumbnail.hostEvents.contains("return"))
}

/// #973 fix1: the first request finds no table; a retried one waits until it is cancelled.
actor RetryTransport973: HTTPTransport {
    private(set) var calls = 0
    func send(_ request: URLRequest, to destination: HTTPDestination) async throws -> HTTPResponse {
        try await send(request, to: destination, onStart: {}, onLoad: {})
    }
    func send(_ request: URLRequest, to destination: HTTPDestination,
              onStart: @escaping @Sendable () async -> Void) async throws -> HTTPResponse {
        try await send(request, to: destination, onStart: onStart, onLoad: {})
    }
    func send(_ request: URLRequest, to destination: HTTPDestination, onStart: @escaping @Sendable () async -> Void,
              onLoad: @escaping @Sendable () -> Void) async throws -> HTTPResponse {
        calls += 1
        await onStart()
        onLoad()
        if calls > 1 { try await Task.sleep(for: .seconds(60)) }
        let body = try JSONSerialization.data(withJSONObject: ["choices": [[
            "index": 0, "message": ["role": "assistant", "content": "no table"], "finish_reason": "stop"]]])
        return HTTPResponse(statusCode: 200, body: body)
    }
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973RetryKeepsTheHostUpAndCancelGivesTheFrontBackOnce() async throws {
    // A clicked Retry on the failure dialog fronts Mado; the retried run must keep the host and its note, so that a
    // clicked Cancel on the working sheet gives the front back once, to the app noted when the host first came up.
    let rig = Rig878Run()
    defer { rig.close() }
    let transport = RetryTransport973()
    let (settings, keys) = (rig.settings, rig.keys)
    rig.adapter.makeFlow = { clipboard, onChange in
        RecogniseTableFlow(settings: settings, credentials: keys, transport: transport, clipboard: clipboard,
                           recordConsent: { _ in }, report: { _ in }, onChange: onChange)
    }
    var cancelWorking: (@MainActor () -> Void)?
    rig.adapter.presentWorking = { _, _, onCancel in cancelWorking = onCancel }
    try await rig.send(.image, image: try png878())
    let (alert, answer) = try #require(rig.failures.first)
    #expect(alert.buttons[1].title == "Retry")
    #expect(rig.hostEvents == ["remember", "show"])
    cancelWorking = nil // the first run's working sheet has ended; wait for the retried run's
    answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 1))
    for _ in 0..<300 where cancelWorking == nil { try await Task.sleep(for: .milliseconds(10)) }
    let cancel = try #require(cancelWorking, "the retried run shows the working sheet")
    #expect(rig.hostEvents == ["remember", "show"], "Retry keeps the host up: no give-back and no second note")
    cancel()
    try await rig.settle()
    #expect(rig.adapter.flow?.state == .cancelled)
    #expect(rig.hostEvents == ["remember", "show", "return"])
    #expect(rig.activations == 0)
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue973AnAppActivatedWhileTheDialogIsUpGetsTheFrontBack() async throws {
    // The dialog's host floats: the user can move to another app (Finder) and click Cancel there later. The front
    // then goes back to Finder, the app the user left, not to the app noted when the host came up (#973 fix1).
    let rig = Rig878Run(enabled: false)
    defer { rig.close() }
    try await rig.send(.setup)
    let report = try #require(rig.activateOtherApp, "the host watches for other apps while it is up")
    report { rig.hostEvents.append("return Finder") }
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["remember", "show", "return Finder"])
    #expect(rig.activateOtherApp == nil, "the watch ends with the host")

    // A late report from the ended watch does not change the next host's note.
    try await rig.send(.setup)
    #expect(rig.activateOtherApp != nil)
    report { rig.hostEvents.append("late") }
    rig.answerGuide?(false)
    try await rig.settle()
    #expect(rig.hostEvents == ["remember", "show", "return Finder", "remember", "show", "return"])

    // Set Up opens Settings on purpose: the watch stops there, so Continue Recognition or Cancel later stays in
    // Mado even if the user visited another app meanwhile.
    let settings = Rig878Run(enabled: false)
    defer { settings.close() }
    try await settings.send(.image, image: try png878())
    #expect(settings.activateOtherApp != nil)
    settings.answerGuide?(true)
    #expect(settings.opened == [.turnOnCloudRecognition])
    #expect(settings.activateOtherApp == nil, "opening Settings ends the watch")
    settings.answerGuide?(false)
    try await settings.settle()
    #expect(!settings.hostEvents.contains("return"))
}

@MainActor @Test(.timeLimit(.minutes(1)))
func issue973TheFrontGoesBackOnlyToARunningShownAppAndOnce() {
    // The noted app may quit or be hidden while the dialog is up (#973 fix1, gpt M2): a quit app is not asked, a
    // hidden one is not revived, and a refused activation is left as it is, with no second try.
    var asked = 0
    let accept = { asked += 1; return true }
    let refuse = { asked += 1; return false }
    #expect(ViewerRecogniseTableAdapter.restoreFront(isTerminated: false, isHidden: false, activate: accept))
    #expect(asked == 1)
    #expect(!ViewerRecogniseTableAdapter.restoreFront(isTerminated: true, isHidden: false, activate: accept))
    #expect(!ViewerRecogniseTableAdapter.restoreFront(isTerminated: false, isHidden: true, activate: accept))
    #expect(asked == 1, "a quit or hidden app is not activated")
    #expect(!ViewerRecogniseTableAdapter.restoreFront(isTerminated: false, isHidden: false, activate: refuse))
    #expect(asked == 2, "a refused activation is asked once, not retried")
}
