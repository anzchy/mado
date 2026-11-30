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
