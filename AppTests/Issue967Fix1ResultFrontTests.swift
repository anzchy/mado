import AppKit
import Testing
import MadoApplication

// #967 fix1 (opus F1, gpt M1): with the helper's activating open gone, a running Mado's capture result panel could
// appear behind the frontmost app and miss the keyboard. Mado now brings itself forward when, and only when, the
// capture path reaches its result; the setup dialog's Cancel, a declined consent and a dismissed failure leave the
// user in the app they were in.

@MainActor @Test(.timeLimit(.minutes(3)))
func issue967Fix1OnlyACaptureResultBringsMadoForward() async throws {
    let ready = Rig878Run()
    defer { ready.close() }
    try await ready.send(.image, image: try png878())
    _ = try #require(ready.adapter.panel)
    #expect(ready.activations == 1, "the result panel comes with Mado in front, so it takes the keyboard")

    let off = Rig878Run(enabled: false)
    defer { off.close() }
    try await off.send(.setup)
    off.answerGuide?(false)
    try await off.settle()
    try await off.send(.image, image: try png878())
    #expect(off.guides.count == 2, "the thumbnail's image request with cloud off shows the off dialog")
    off.answerGuide?(false)
    try await off.settle()
    #expect(off.activations == 0, "cancelling the setup or off dialog never brings Mado forward")

    let declined = Rig878Run(consent: false)
    defer { declined.close() }
    try await declined.send(.image, image: try png878())
    declined.answerConsent?(false)
    try await declined.settle()
    #expect(declined.adapter.panel == nil)
    #expect(declined.activations == 0, "a declined consent never brings Mado forward")

    let failed = Rig878Run(content: "no table")
    defer { failed.close() }
    try await failed.send(.image, image: try png878())
    let (alert, answer) = try #require(failed.failures.first)
    #expect(alert.buttons.last?.title == "Cancel")
    answer(NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertThirdButtonReturn.rawValue + 1))
    try await failed.settle()
    #expect(failed.activations == 0, "a dismissed failure never brings Mado forward")
}
