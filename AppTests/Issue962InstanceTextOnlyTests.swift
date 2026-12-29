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

    #expect(await sender.sendImage(first, visibleFrame: frame, clipboardCount: 0) == nil)
    try await firstMado.settle()
    let firstNonce = try #require(firstClaim.current())
    target = secondMado
    #expect(await sender.sendImage(second, visibleFrame: frame, clipboardCount: 0) == nil)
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
    #expect(await sender.sendImage(first, visibleFrame: frame, clipboardCount: 0) == nil)
    try await failedMado.settle()
    target = otherMado
    #expect(await sender.sendImage(second, visibleFrame: frame, clipboardCount: 0) == nil)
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

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962Fix1RequestedImageSurvivesNextAcceptedImageUntilDelivery() async throws {
    let suite = "mado.issue962.fix1.requested.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claims = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let owner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let rig = Rig878Run()
    defer { rig.close() }
    rig.receiver.textOnlyClaim = owner
    let outgoing = Store878()
    let sender = CaptureTableSender(store: outgoing, wake: { _ in
        let sent = try #require(outgoing.take())
        #expect(rig.store.write(sent.request, image: sent.image))
        rig.receiver.receive()
    })
    sender.post = {}
    sender.after = { _, _ in }
    sender.isCurrentRun = { claims.hasClaim($0) }
    let a = try png962(13), b = try png962(17)
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    #expect(await sender.sendImage(a, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    let nonceA = try #require(owner.current())
    try #require(rig.adapter.panel).onRecogniseTextOnly()
    let signalA = try #require(rig.posted.last)
    #expect(signalA == UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonceA))
    #expect(await sender.sendImage(b, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    let nonceB = try #require(owner.current())
    #expect(nonceA != nonceB)
    #expect(claims.hasClaim(nonceA), "A remains requested until its exact helper delivery")
    var localOCR: [Data] = []
    sender.performTextOnly(notification: UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonceB), claims: claims) {
        localOCR.append($0.png)
    }
    #expect(localOCR.isEmpty, "B's unrequested claim cannot consume A")
    sender.performTextOnly(notification: signalA, claims: claims) { localOCR.append($0.png) }
    sender.performTextOnly(notification: signalA, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [a], "A is delivered once after B is accepted")
    #expect(claims.hasClaim(nonceB), "consuming A does not consume B")
    try #require(rig.adapter.panel).onRecogniseTextOnly()
    let signalB = try #require(rig.posted.last)
    sender.performTextOnly(notification: signalB, claims: claims) { localOCR.append($0.png) }
    sender.performTextOnly(notification: signalB, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [a, b], "B still owns its own image and is delivered once")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962Fix1ReplacingDisplayedFailureKeepsNewClaimAndImage() async throws {
    let suite = "mado.issue962.fix1.failure.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claims = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let owner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let rig = Rig878Run(content: "no table")
    defer { rig.close() }
    rig.receiver.textOnlyClaim = owner
    let outgoing = Store878()
    let sender = CaptureTableSender(store: outgoing, wake: { _ in
        let sent = try #require(outgoing.take())
        #expect(rig.store.write(sent.request, image: sent.image))
        rig.receiver.receive()
    })
    sender.post = {}
    sender.after = { _, _ in }
    sender.isCurrentRun = { claims.hasClaim($0) }
    let a = try png962(19), b = try png962(23)
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    #expect(await sender.sendImage(a, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    let nonceA = try #require(owner.current())
    #expect(rig.adapter.panel == nil)
    #expect(rig.failures.count == 1)
    #expect(await sender.sendImage(b, visibleFrame: frame, clipboardCount: 0) == nil)
    try await rig.settle()
    let nonceB = try #require(owner.current())
    #expect(nonceB != nonceA)
    #expect(!claims.hasClaim(nonceA), "old unrequested failure is dismissed")
    #expect(claims.hasClaim(nonceB), "old flow teardown cannot clear B")
    #expect(rig.failures.count == 2)
    rig.failures[1].1(.alertThirdButtonReturn)
    let signalB = try #require(rig.posted.last)
    #expect(signalB == UserDefaultsCaptureTableTextOnlyClaim.notification(for: nonceB))
    var localOCR: [Data] = []
    sender.performTextOnly(notification: signalB, claims: claims) { localOCR.append($0.png) }
    sender.performTextOnly(notification: signalB, claims: claims) { localOCR.append($0.png) }
    #expect(localOCR == [b], "the replacement's fallback invokes OCR once on B")
}

@MainActor @Test(.timeLimit(.minutes(3)))
func issue962Fix1StalledSignalsHaveBoundedHeldImages() async throws {
    let suite = "mado.issue962.fix1.bound.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let claims = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
    let sender = CaptureTableSender(store: Store878(), wake: { _ in })
    sender.post = {}
    sender.after = { _, _ in }
    sender.isCurrentRun = { claims.hasClaim($0) }
    var nonces: [UUID] = []
    var owners: [UserDefaultsCaptureTableTextOnlyClaim] = []
    var released: [UUID] = []
    sender.didHold = { nonce in
        let owner = UserDefaultsCaptureTableTextOnlyClaim(defaults: defaults)
        owner.write(nonce)
        owners.append(owner)
        nonces.append(nonce)
    }
    sender.didRelease = { nonce in
        released.append(nonce)
        claims.discardHeld(nonce)
    }
    let frame = NSRect(x: 0, y: 0, width: 640, height: 480)
    for width in 4...20 {
        #expect(await sender.sendImage(try png962(width), visibleFrame: frame, clipboardCount: 0) == nil)
    }
    #expect(nonces.count == 17)
    #expect(released == [nonces[0]], "only the oldest image expires at the finite limit")
    #expect(!claims.hasClaim(nonces[0]), "expiry clears its stale claim")
    #expect(sender.takeForTextOnly(claim: nonces[0]) == nil)
    let secondImage = try png962(5)
    #expect(sender.takeForTextOnly(claim: nonces[1])?.png == secondImage)
}
