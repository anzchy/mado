import AppKit
import Foundation
import Testing
import MadoApplication
import MadoInfrastructure

// Two simulated live Mado receivers use separate table flows and the same isolated App Group defaults. The helper
// sender is one process. All PNGs are generated here; Transport878 is a fake, not a cloud request.
private func png962(_ width: Int) throws -> Data {
    let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    return try #require(rep.representation(using: .png, properties: [:]))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962TwoMadoResultsEachInvokeLocalOCRWithTheirOwnImage() async throws {
    let suite = "mado.issue962.apps.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claims = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let firstClaim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let secondClaim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let firstMado = Rig878Run(), secondMado = Rig878Run()
    defer { firstMado.close(); secondMado.close() }
    firstMado.receiver.textOnlyClaim = firstClaim
    secondMado.receiver.textOnlyClaim = secondClaim

    let outgoing = Store878()
    var target = firstMado
    let sender = CaptureTableSender(store: outgoing, wake: { _ in
        let sent = try #require(outgoing.take())
        #expect(target.store.write(sent.request, image: sent.image))
        target.receiver.receive()
    })
    sender.post = {}
    sender.after = { _, _ in }
    sender.isCurrentRun = { claims.hasClaim($0) }
    var registered: [UUID] = []
    sender.didHold = { registered.append($0) }
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    let first = try png962(5), second = try png962(9)

    #expect(await sender.sendImage(first, visibleFrame: frame) == nil)
    try await firstMado.settle()
    let firstNonce = try #require(firstClaim.current())
    target = secondMado
    #expect(await sender.sendImage(second, visibleFrame: frame) == nil)
    try await secondMado.settle()
    let secondNonce = try #require(secondClaim.current())
    #expect(firstNonce != secondNonce)
    #expect(Set(registered) == [firstNonce, secondNonce])
    #expect(await firstMado.transport.sentImage() == first)
    #expect(await secondMado.transport.sentImage() == second)

    var localOCR: [Data] = []
    sender.performTextOnly(notification: CaptureBarIdentity.tableTextOnlyNotification, claims: claims) {
        localOCR.append($0.png)
    }
    sender.performTextOnly(notification: UserDefaultsCaptureTableTextOnlyClaim.notification(for: UUID()), claims: claims) {
        localOCR.append($0.png)
    }
    #expect(localOCR.isEmpty, "an ambiguous or absent claim cannot invoke local OCR")

    let firstPanel = try #require(firstMado.adapter.panel)
    let secondPanel = try #require(secondMado.adapter.panel)
    firstPanel.onRecogniseTextOnly()
    secondPanel.onRecogniseTextOnly()
    let firstSignal = try #require(firstMado.posted.last)
    let secondSignal = try #require(secondMado.posted.last)
    #expect(firstSignal != secondSignal)
    sender.performTextOnly(notification: firstSignal, claims: claims) { localOCR.append($0.png) }
    sender.performTextOnly(notification: secondSignal, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [first, second], "each action invokes OCR for its own image")
    sender.performTextOnly(notification: firstSignal, claims: claims) { localOCR.append($0.png) }
    sender.performTextOnly(notification: secondSignal, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [first, second], "duplicate notifications invoke nothing")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962FailureFallbackUsesTheOwningMadosImage() async throws {
    let suite = "mado.issue962.failure.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claims = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let failedClaim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let otherClaim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let failedMado = Rig878Run(content: "no table"), otherMado = Rig878Run()
    defer { failedMado.close(); otherMado.close() }
    failedMado.receiver.textOnlyClaim = failedClaim
    otherMado.receiver.textOnlyClaim = otherClaim
    let outgoing = Store878()
    var target = failedMado
    let sender = CaptureTableSender(store: outgoing, wake: { _ in
        let sent = try #require(outgoing.take())
        #expect(target.store.write(sent.request, image: sent.image))
        target.receiver.receive()
    })
    sender.post = {}
    sender.after = { _, _ in }
    sender.isCurrentRun = { claims.hasClaim($0) }
    let first = try png962(6), second = try png962(10)
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    #expect(await sender.sendImage(first, visibleFrame: frame) == nil)
    try await failedMado.settle()
    target = otherMado
    #expect(await sender.sendImage(second, visibleFrame: frame) == nil)
    try await otherMado.settle()
    let (_, answerFailure) = try #require(failedMado.failures.first)
    answerFailure(.alertThirdButtonReturn)
    let signal = try #require(failedMado.posted.last)
    var localOCR: [Data] = []
    sender.performTextOnly(notification: signal, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [first], "failure fallback invokes local OCR on the failed run's image")
    #expect(otherMado.adapter.panel != nil)
    #expect(claims.hasClaim(try #require(otherClaim.current())))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962LateResultActionCannotTakeAnotherRun() async throws {
    let suite = "mado.issue962.late.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let rig = Rig878Run()
    defer { rig.close() }
    rig.receiver.textOnlyClaim = claim
    let first = try png962(5), second = try png962(11)
    try await rig.send(.image, image: first)
    let firstNonce = try #require(claim.current())
    let panel = try #require(rig.adapter.panel)
    let staleAction = panel.onRecogniseTextOnly
    panel.onClose()
    #expect(!claim.hasClaim(firstNonce), "closing a result clears its unrequested claim")
    try await rig.send(.image, image: second)
    let nextNonce = try #require(claim.current())
    staleAction()
    #expect(rig.posted.isEmpty)
    #expect(claim.current() == nextNonce)
    #expect(claim.hasClaim(nextNonce))
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962DismissingFailureClearsUnrequestedClaim() async throws {
    let suite = "mado.issue962.dismiss.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claim = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let rig = Rig878Run(content: "no table")
    defer { rig.close() }
    rig.receiver.textOnlyClaim = claim
    try await rig.send(.image, image: png962(7))
    let nonce = try #require(claim.current())
    let (alert, answer) = try #require(rig.failures.first)
    #expect(alert.buttons.last?.title == "Cancel")
    let cancel = NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                                             + alert.buttons.count - 1)
    answer(cancel)
    #expect(!claim.hasClaim(nonce), "dismissing the failure clears an unrequested claim")
    #expect(rig.posted.isEmpty)
}
